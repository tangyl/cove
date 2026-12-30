import AppKit
import Security

enum Tools {
    static let help="""
    \(ToolGuide.usage)

    常用入口
      cove --guide                 打印可复制给 AI 编程工具的调用与等待指引
      cove exec --help             查看完整代理语法
      cove <别名> [参数…]    调用当前库绑定的程序，例如 cove glab mr list
      cove kubectl [--context 名称] [-n 命名空间] get pods    详情见 cove kubectl --help
      cove create api-key | ssh-key   在 Cove 新建，参数见 cove create --help
      cove status                  查看锁定、保存和同步状态
      cove doctor                  诊断连接、同步、授权和程序绑定
      cove search <关键词…>         查找条目，只显示类型、标题和短 ID
      cove ls [cove://包名/目录]    列出文件包或当前目录
      cove tree [cove://包名/目录]  查看子目录和文件树
      cove auth list              查看本机已记住的命令授权
      cove auth revoke --temporary  撤销限时和本次解锁授权
      cove auth revoke <UUID>     撤销一条授权
      cove cp [-rn] [--dry-run] <本地路径> cove://<文件包名>[/相对路径]
      cove cp [-rn] [--dry-run] cove://<文件包名>[/相对路径] <本地路径>    覆盖或导出需要逐次审批
      cove agent <别名>    将 SSH 密钥加入 Mac 的 ssh-agent，限时 5 分钟
      cove run <别名>      在绑定目录运行预先选择的程序，不接收额外参数
      cove exec <别名> -- <绑定程序> [参数…]    传入参数并保留终端输入、输出和退出码
      cove exec aliyun-prod -- aliyun sts GetCallerIdentity
    锁库时核对命令后轻触 Touch ID 即允许一次。需要先看账号时，先勾选「先核对目标」。PIN 仍需核对。
    切走后从菜单栏的 Cove 图标找回审批。长期授权需解锁并明确选择。请勿传入或打印密钥。
    """
    static func cli(socketURL:URL=LocalLink.file,arguments:[String]=CommandLine.arguments)->Never {
        var args=arguments
        let name=URL(fileURLWithPath:args[0]).lastPathComponent
        let linked = !["cove","cove2"].contains(name)
        if !linked,let message=ToolGuide.localHelp(Array(args.dropFirst())){print(message);exit(0)}
        if !linked,args.count==3,["help","--help"].contains(args[1]),args[2]=="kubectl"{args=["cove","kubectl","--help"]}
        if !linked,args.count>1,args[1]=="kubectl"{
            let words=Array(args.dropFirst(2))
            if words.first=="import"{VaultCLI.run("kube-import",Array(words.dropFirst()),socketURL)}
            if words.isEmpty || words==["--help"]{
                print("""
                用 cove kubectl 替代 kubectl，保留受支持的参数。Cove 接管集群凭据，无需手动配置 Token。
                看到等待提示后请保持进程运行，等本人审批，勿重复执行或绕过 Cove。
                cove kubectl [--context 名称] [-n 命名空间] <操作> [参数…]
                  cove kubectl import ~/.kube/config
                  cove kubectl get pods
                  cove kubectl --context prod -n default logs my-pod
                  cove kubectl --context prod exec -it my-pod -- sh
                在 Cove 的 Kubernetes 分类导入 kubeconfig 并绑定程序。多上下文且没有默认项时须指定 --context。
                get pods / nodes 可精确记住。describe、logs、exec、port-forward、apply -f 本地文件（≤ 15 KiB）、
                patch、scale、rollout、delete、top 等逐次审批。禁用 Secret、配置导出、身份覆盖和未知选项。
                """);exit(0)
            }
            execCLI(ExecCommand(alias:"kubectl",argv:["kubectl"]+words),socketURL:socketURL,shortcut:"cove")
        }
        if !linked,args.count>1,VaultCLI.commands.contains(args[1]){VaultCLI.run(args[1],Array(args.dropFirst(2)),socketURL)}
        let unified = !linked && args.count>1 && ToolRule.directAlias(args[1])
        let shortcut = linked ? "yes":unified ? "cove":"no"
        if linked || unified {
            if unified {args.removeFirst()}
            let alias=unified ? args[0]:name
            do{
                let socket=try LocalLink.link(socketURL)
                try PipeIO.send(["origin":"cove-cli","action":"resolve","alias":alias],socket)
                let mapping=try PipeIO.read(socket)
                try socket.close()
                if mapping["mode"]=="locked"{
                    lockedShortcut(args,alias:alias,shortcut:shortcut,socketURL:socketURL)
                }
                guard let expanded=ExecCommand.expand(args,mapping) else{
                    FileHandle.standardError.write(Data(("Cove · "+(mapping["error"] ?? "此别名不接受参数，请检查 exec 授权。")+"\n").utf8));exit(2)
                }
                args=expanded
            }catch{FileHandle.standardError.write(Data("请先打开并解锁 Cove。\n".utf8));exit(1)}
        }
        if let command=ExecCommand.parse(args){execCLI(command,socketURL:socketURL,shortcut:shortcut)}
        if !linked,args.count>1,args[1]=="help"{print(help);exit(2)}
        guard args.count==3,["agent","run"].contains(args[1]),ToolRule.validAlias(args[2]) else{print(help);exit(2)}
        do{
            let handle=try LocalLink.link(socketURL)
            let cwd=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
            try PipeIO.send(["origin":"cove-cli","action":args[1],"alias":args[2],"cwd":cwd,"agent":ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? "","shortcut":shortcut],handle)
            let result=try reviewedReply(handle)
            if let status=result["status"]{print(status);exit(0)}
            print(result["error"] ?? "操作未完成。")
        }catch{print("请打开 Cove 并解锁。若程序运行较久，请在 Cove 中确认状态。")}
        exit(1)
    }
    @MainActor static func askPass()->Never {
        var path=[CChar](repeating:0,count:4096)
        guard proc_pidpath(getppid(),&path,UInt32(path.count))>0,String(cString:path)=="/usr/bin/ssh-add" else{exit(1)}
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        let panel=NSAlert(),field=NSSecureTextField(frame:.init(x:0,y:0,width:330,height:26))
        panel.messageText="解锁 OpenSSH 私钥"
        panel.informativeText="私钥口令仅用于本次 ssh-add，不会保存。"
        panel.accessoryView=field;panel.window.initialFirstResponder=field;panel.window.sharingType = .none
        panel.addButton(withTitle:"取消");panel.addButton(withTitle:"解锁")
        app.activate(ignoringOtherApps:true)
        guard panel.runModal() == .alertSecondButtonReturn else{exit(1)}
        FileHandle.standardOutput.write(Data((field.stringValue+"\n").utf8));field.stringValue="";exit(0)
    }
    static func launch(_ row:Row,_ rule:ToolRule,agent:String?,cwd:String)throws->Bool {
        let p=try start(row,rule,agent:agent,cwd:cwd)
        p.waitUntilExit()
        return p.terminationStatus==0
    }
    static func start(_ row:Row,_ rule:ToolRule,agent:String?,cwd:String)throws->Process {
        guard !row.credentialExpired,!row.bin,rule.issue(row,others:[],cwd:cwd)==nil else{throw Failure.invalid}
        let p=Process()
        p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        if row.kind=="SSH 密钥"{
            guard let agent,!agent.isEmpty,let binary=Bundle.main.executableURL else{throw Failure.invalid}
            var st=stat()
            guard lstat(agent,&st)==0,(st.st_mode & S_IFMT)==S_IFSOCK,st.st_uid==getuid() || st.st_uid==0 else{throw Failure.invalid}
            p.executableURL=URL(fileURLWithPath:"/usr/bin/ssh-add")
            p.arguments=["-t","300","-"]
            p.environment=["SSH_AUTH_SOCK":agent,"PATH":"/usr/bin:/bin","SSH_ASKPASS":binary.path,"SSH_ASKPASS_REQUIRE":"force","COVE_ASKPASS":"1","DISPLAY":":0"]
            let pipe=Pipe();p.standardInput=pipe;try p.run()
            defer{try? pipe.fileHandleForWriting.close()}
            try pipe.fileHandleForWriting.write(contentsOf:Data((row.secret.trimmingCharacters(in:.whitespacesAndNewlines)+"\n").utf8))
            try pipe.fileHandleForWriting.close()
        }else{
            guard CommandParsers.access(rule,op:"run",args:[]) != .deny else{throw Failure.invalid}
            p.executableURL=URL(fileURLWithPath:rule.program)
            var environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"]
            for field in row.api.items(row){
                guard environment.updateValue(field.value,forKey:field.name)==nil else{throw Failure.invalid}
            }
            p.environment=environment
            p.currentDirectoryURL=URL(fileURLWithPath:rule.project);p.arguments=[]
            try p.run()
        }
        return p
    }
}

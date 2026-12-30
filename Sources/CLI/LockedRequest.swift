import Foundation

// The locked client does not know the executable yet. Keep the argument vector
// intact until the Mac can resolve the alias inside this one approval.
struct LockedRequest {
    let action,alias,cwd,shortcut:String
    let words:[String]
    let agent:String?

    init?(_ query:Msg){
        guard query["origin"]=="cove-cli",let action=query["action"],
              let alias=query["alias"],ToolRule.validAlias(alias),
              let cwd=query["cwd"],cwd.hasPrefix("/"),ExecCommand.displayable(cwd) else{return nil}
        self.action=action;self.alias=alias;self.cwd=cwd
        agent=query["agent"]
        shortcut=query["shortcut"] ?? "no"
        switch action {
        case "shortcut","exec":
            var frame=query
            frame["action"]="exec"
            guard let input=ExecCommand(request:frame),input.argv.first?.isEmpty==false,
                  input.argv.allSatisfy(ExecCommand.displayable) else{return nil}
            if action=="shortcut" {
                guard ["cove","yes"].contains(shortcut),input.argv[0]==alias else{return nil}
            }
            words=input.argv
        case "run","agent":
            guard query["argv"]==nil else{return nil}
            words=[]
        default:return nil
        }
    }

    var invocation:[String]{
        switch action {
        case "shortcut":return (shortcut=="cove" ? ["cove"]:[])+words
        case "exec":
            if shortcut=="cove",words.first==alias{return ["cove"]+words}
            return ["cove","exec",alias,"--"]+words
        default:return ["cove",action,alias]
        }
    }
    var commandLine:String {invocation.map(Caller.quote).joined(separator:" ")}
    func preview(_ caller:Caller,file:URL?=nil)->TouchRequest {
        let kube=alias=="kubectl" ? KubeInvocation(Array(words.dropFirst())):nil
        let warning:String
        if let kube{
            warning=(kube.context==nil ? "使用库中默认或唯一的上下文。":"")+kube.warning
        }else if action=="agent"{
            warning="密钥将加载到系统 ssh-agent，5 分钟内能访问代理的程序都可请求签名。"
        }else if action=="shortcut" && words.count==1{
            warning="按库中别名执行绑定程序或将密钥加载到 ssh-agent 5 分钟。"
        }else{warning="绑定程序及其子进程可以读取和使用本次凭据。"}
        var extra=[TouchRequest.Field("terminal","进程路径",caller.chain.map{Caller.safe($0.path)}.joined(separator:"\n"))]
        if let file{extra.insert(.init("lock","密码库",Caller.safe(file.lastPathComponent)),at:0)}
        return TouchRequest(title:"命令授权",symbol:"terminal.fill",subject:"主库保持锁定 · "+alias,
            badge:"仅这一次",command:commandLine,fields:[
                .init("person.crop.circle","本机用户",Caller.safe(NSUserName())+" · UID "+String(caller.uid)),
                .init("arrow.turn.down.right","调用来源",caller.chain.isEmpty ? "父进程不可见":caller.chain.map{Caller.safe($0.summary)}.joined(separator:" ← ")),
                .init("folder","执行目录",Caller.safe(cwd))],
            extra:extra,notice:"将使用此别名绑定的凭据和目标。验证后自动核对并执行。",
            warning:warning,touchApprovesCommand:true)
    }

    func resolve(_ row:Row)throws->(String,ExecCommand?){
        guard let rule=row.tool,rule.alias==alias else{throw Failure.invalid}
        switch action {
        case "shortcut":
            if row.kind=="API Key",rule.allowExec==true {
                let program=URL(fileURLWithPath:rule.program).lastPathComponent
                return ("exec",ExecCommand(alias:alias,argv:[program]+words.dropFirst()))
            }
            guard words.count==1 else{throw Failure.invalid}
            return (row.kind=="SSH 密钥" ? "agent":"run",nil)
        case "exec":return (action,ExecCommand(alias:alias,argv:words))
        default:return (action,nil)
        }
    }
}

extension Tools {
    static func lockedShortcut(_ arguments:[String],alias:String,shortcut:String,socketURL:URL)->Never{
        let command=ExecCommand(alias:alias,argv:[alias]+arguments.dropFirst())
        do{
            let cwd=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
            let socket=try LocalLink.link(socketURL)
            let query=["origin":"cove-cli","action":"shortcut","alias":alias,"shortcut":shortcut,
                       "cwd":cwd,"agent":ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? "",
                       "argv":try command.encoded()]
            try PipeIO.send(query,socket)
            let reply=try reviewedReply(socket)
            try socket.close()
            if let error=reply["error"]{FileHandle.standardError.write(Data(("Cove · "+error+"\n").utf8));exit(1)}
            if let status=reply["status"],arguments.count==1{print(status);exit(0)}
            let grant=try ExecGrant.receive(reply)
            guard let name=grant.arguments.first,!name.isEmpty else{throw Failure.invalid}
            // Only the executable name comes from the approved binding. The
            // original arguments still have to match byte-for-byte at exec.
            try grant.replaceProcess(ExecCommand(alias:alias,argv:[name]+arguments.dropFirst()))
        }catch{
            FileHandle.standardError.write(Data("Cove · 未完成单次授权，请检查连接、程序绑定和请求参数。\n".utf8))
            exit(1)
        }
    }
}

import Foundation
@main struct ExecTests{
    static func main()throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(90);setbuf(stdout,nil)
        let a=CommandLine.arguments
        if a.count>2{
            Tools.cli(socketURL:URL(fileURLWithPath:a[1]),arguments:Array(a.dropFirst(2)))
        }
        let fm=FileManager.default,dir=URL(fileURLWithPath:"/tmp/CoveExec-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:dir)}
        let socket=dir.appendingPathComponent("test.sock"),program=dir.appendingPathComponent("aliyun")
        let script="""
        #!/bin/sh
        [ "$ALIBABA_CLOUD_ACCESS_KEY_ID" = "fictional-id" ] || exit 51
        [ "$ALIBABA_CLOUD_ACCESS_KEY_SECRET" = "fictional-secret" ] || exit 52
        [ "$ALIBABA_CLOUD_IGNORE_PROFILE" = "TRUE" ] || exit 53
        [ -z "$INHERITED_VAR" ] || exit 54
        [ "$#" = 3 ] && [ "$2" = 'a b' ] && [ "$3" = '$(exit 1)' ] || exit 55
        read -r answer
        echo "$1 $answer"
        echo "diagnostic" >&2
        exit 19
        """
        try script.write(to:program,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:program.path)
        let rule=ToolRule(alias:"aliyun-demo",project:dir.path,program:program.path,digest:try ToolRule.checksum(program.path),allowExec:true)
        precondition(ToolRule.lookup("aliyun",in:[".","relative",dir.path])==program.path)
        for bad in ["../aliyun","./aliyun","aliyun version","$(echo)","aliyun;echo","-x",""] {
            precondition(ToolRule.lookup(bad,in:[dir.path])==nil)
        }
        let link=dir.appendingPathComponent("alias-cli")
        try fm.createSymbolicLink(at:link,withDestinationURL:program)
        let bound=try rule.bindingProgram(link.path)
        precondition(bound.program==program.path && bound.digest==rule.digest && bound.signatureLabel?.contains("未签名")==true)
        precondition((try? bound.resolved(dir.path)) != nil)
        try fm.removeItem(at:link)
        try fm.createSymbolicLink(at:link,withDestinationURL:URL(fileURLWithPath:"/usr/bin/true"))
        precondition((try? bound.resolved(dir.path))==nil)
        let apple=try rule.bindingProgram("/usr/bin/true")
        precondition(apple.signatureLabel?.contains("有效")==true)
        print("PASS executable lookup, input restrictions, unsigned script, Apple signature and symlink retarget refusal")
        let row=Row(title:"sample",secret:"fictional-secret",kind:"API Key",credential:Credential(provider:"阿里云",identifier:"fictional-id"),tool:rule)
        let cmd=ExecCommand.parse(["cove","exec","aliyun-demo","--","aliyun","sts","a b","$(exit 1)"])!
        precondition(ExecCommand.parse(ExecCommand.expand(["aliyun-demo","sts","a b","$(exit 1)"],["mode":"exec","program":"aliyun"])!)==cmd)
        precondition(ExecCommand.expand(["key","args"],["mode":"agent"])==nil)
        precondition(ExecCommand.expand(["key"],["mode":"agent"])==["cove","agent","key"])
        let manager=ShortcutManager(folder:dir,executable:a[0],search:[])
        precondition(manager.sync([row],previous:[]).0.isEmpty && !manager.owns(rule.alias))
        let initial=manager.sync([row],previous:[],create:rule.alias)
        precondition(initial.0==[rule.alias] && manager.owns(rule.alias))
        var renamed=row;renamed.tool?.alias="company-ops"
        precondition(manager.sync([row],previous:initial.0).0==initial.0)
        precondition(manager.sync([row],previous:initial.0,remove:rule.alias).0.isEmpty && !manager.owns(rule.alias))
        _=manager.sync([row],previous:[],create:rule.alias)
        let updated=manager.sync([renamed],previous:initial.0,create:"company-ops")
        precondition(updated.0==["company-ops"] && !manager.owns(rule.alias))
        renamed.bin=true
        precondition(manager.sync([renamed],previous:updated.0).0.isEmpty && !manager.owns("company-ops"))
        renamed.bin=false;renamed.tool?.alias="aliyun"
        precondition(manager.sync([renamed],previous:[],create:"aliyun").1["aliyun"] != nil)
        print("PASS shortcut creation, rename, removal, existing program preserved")
        precondition(ExecCommand.parse(["cove","exec","bad","aliyun"])==nil)
        var legacy=rule;legacy.allowExec=nil
        precondition(cmd.issue(row,legacy) != nil)
        for input in [["echo","sts"],["./aliyun"],["/bin/aliyun"],["aliyun","configure","get"],["aliyun","--profile=other"],["aliyun","a\nb"]]{
            precondition(ExecCommand(alias:rule.alias,argv:input).issue(row,rule) != nil)
        }
        precondition((try? ExecGrant(cmd,row,rule,cwd:"/"))==nil)
        var expired=row;expired.credential?.expires=1
        precondition((try? ExecGrant(cmd,expired,rule,cwd:dir.path))==nil)
        print("PASS exec parsing, shortcut, legacy opt-out, pin, expiry, argument and directory checks")
        // Use the managed binding end-to-end, including the unknown arguments.
        precondition(cmd.issue(row,rule)==nil)
        let blocked=ExecCommand(alias:rule.alias,argv:["aliyun","configure","get"])
        precondition((try? ExecGrant(blocked,row,rule,cwd:dir.path))==nil)
        let path=URL(fileURLWithPath:"/opt/homebrew/bin/aliyun").resolvingSymlinksInPath().path
        let real=ToolRule(alias:"aliyun-version",project:dir.path,program:path,digest:try ToolRule.checksum(path),allowExec:true)
        let realRow=Row(title:"version only",secret:"fictional-secret",kind:"API Key",credential:row.credential,tool:real)
        try LocalLink.start(socket){handle in
            do{
                let msg=try PipeIO.read(handle,limit:32768)
                if msg["action"]=="resolve"{
                    try PipeIO.send(["mode":"exec","program":"aliyun"],handle);return
                }
                guard let caller=Caller(handle),caller.chain.first?.pid==getpid(),let request=ExecCommand(request:msg) else{throw Failure.invalid}
                let version=request.argv==["aliyun","version"]
                guard version || request==cmd else{throw Failure.invalid}
                var grant=try ExecGrant(request,version ? realRow:row,version ? real:rule,cwd:msg["cwd"]!)
                try PipeIO.send(["wait":version ? "bounded":"caller","review":caller.review(CommandSummary(op:"exec",rule:version ? real:rule,args:Array(request.argv.dropFirst())),op:"exec",rule:version ? real:rule)],handle)
                try grant.deliver(to:handle)
            }catch{try? PipeIO.send(["error":"refused"],handle)}
        }
        func run(_ args:[String])throws->(Int32,String,String){
            let process=Process();process.executableURL=URL(fileURLWithPath:a[0])
            process.currentDirectoryURL=dir;process.arguments=[socket.path]+args
            process.environment=["INHERITED_VAR":"should-not-propagate"]
            let input=Pipe(),output=Pipe(),error=Pipe()
            process.standardInput=input;process.standardOutput=output;process.standardError=error
            try process.run();try input.fileHandleForWriting.write(contentsOf:Data("hello\n".utf8));try input.fileHandleForWriting.close()
            process.waitUntilExit()
            return (process.terminationStatus,String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self),String(decoding:error.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self))
        }
        for args in [["cove"],["cove","--help"],["cove","help"],["cove","exec","--help"],["cove","help","gh"],["cove","--guide"],["cove","kubectl","--help"]]{
            let text=try run(args)
            precondition(text.0==0 && text.2.isEmpty && text.1.contains("cove kubectl") && text.1.contains("本人") && text.1.contains("审批"))
        }
        precondition(ToolGuide.agent.contains("同一个任务") && ToolGuide.agent.contains("不要") && !ToolGuide.agent.contains("fictional"))
        print("PASS offline help and AI instructions, no authorization for usage examples")
        let r=try run(["cove","exec",rule.alias,"--"]+cmd.argv)
        precondition(r.2.contains(ToolGuide.wait) && !r.1.contains("审批"))
        precondition(r.0==19 && r.1=="sts hello\n" && r.2.hasSuffix("diagnostic\n") && r.2.contains("用户") && r.2.contains("cove aliyun-demo sts [隐藏 2 项]") && !r.2.contains("a b") && !r.2.contains("$(exit") && r.2.contains("(\(getpid()))") && !r.2.contains("fictional"), "child status \(r.0)")
        let compact=try run(["cove",rule.alias]+cmd.argv.dropFirst())
        precondition(compact.0==19 && compact.1==r.1 && compact.2.contains("cove aliyun-demo sts [隐藏 2 项]") && !compact.2.contains("a b"))
        precondition(!ToolRule.directAlias("exec") && !ToolRule.directAlias("run") && !ToolRule.directAlias("agent"))
        print("PASS cove alias with original argument boundaries and review")
        let version=try run(["aliyun-version","version"])
        precondition(!version.2.contains(ToolGuide.wait))
        precondition(version.0==0 && version.2.contains("aliyun-version version") && version.1.contains(".") && !version.1.contains("fictional"))
        print("PASS real Aliyun CLI version via isolated exec and shortcut",version.1.trimmingCharacters(in:.whitespacesAndNewlines))
        try "changed".write(to:program,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:program.path)
        precondition((try? rule.resolved(dir.path))==nil)
        let denied=try run(["aliyun-demo"]+cmd.argv.dropFirst())
        precondition(denied.0==1 && denied.1.isEmpty && !denied.2.contains("fictional"))
        print("PASS signed peer, direct argv, no expansion, stdin/output/error, exit code and changed program refused")
        let worker=URL(fileURLWithPath:a[1]),password=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:password),worker:worker)
        var item=row;item.group=db.groups[0].id
        let result=try Store.run(Request(op:"edit",password:password,blob:db.blob,row:item),worker:worker)
        let reopened=try Store.run(Request(op:"open",password:password,blob:result.blob),worker:worker)
        precondition(reopened.rows[0].tool?.allowExec==true)
        print("PASS KDBX exec opt-in roundtrip")
    }
}

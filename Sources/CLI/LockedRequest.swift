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
        case "exec":return ["cove","exec",alias,"--"]+words
        default:return ["cove",action,alias]
        }
    }
    var commandLine:String {invocation.map(Caller.quote).joined(separator:" ")}
    func preview(_ caller:Caller)->TouchRequest {
        TouchRequest(title:"解锁本次请求",symbol:"lock.shield",subject:"主窗口保持锁定",
            command:commandLine,fields:[
                .init("person.crop.circle","本机用户",Caller.safe(NSUserName())+" · UID "+String(caller.uid)),
                .init("arrow.turn.down.right","调用来源",caller.chain.isEmpty ? "父进程不可见":caller.chain.map{Caller.safe($0.summary)}.joined(separator:" ← ")),
                .init("folder","执行目录",Caller.safe(cwd))],
            extra:[.init("terminal","进程路径",caller.chain.map{Caller.safe($0.path)}.joined(separator:"\n"))],
            notice:"本机验证后还需核对凭据与目标。此时不会执行命令。")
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

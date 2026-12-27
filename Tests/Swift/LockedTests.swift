import Foundation

@main struct LockedTests {
    @MainActor static func main()async throws{
        let arguments=CommandLine.arguments
        if arguments.count>2{Tools.cli(socketURL:URL(fileURLWithPath:arguments[1]),arguments:Array(arguments.dropFirst(2)))}
        signal(SIGPIPE,SIG_IGN);umask(0o077);alarm(120);setbuf(stdout,nil)
        for wait in ["caller","bounded"] {
            var pair=[Int32](repeating:0,count:2)
            precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&pair)==0)
            let client=FileHandle(fileDescriptor:pair[0]),server=FileHandle(fileDescriptor:pair[1])
            var t=timeval(tv_sec:1,tv_usec:0)
            precondition(setsockopt(pair[0],SOL_SOCKET,SO_RCVTIMEO,&t,socklen_t(MemoryLayout.size(ofValue:t)))==0)
            precondition(LocalLink.waiting(server))
            try PipeIO.send(["review":"local fixture","wait":wait],server)
            try PipeIO.send(["status":"done"],server)
            let result=try Tools.reviewedReply(client)
            var len=socklen_t(MemoryLayout.size(ofValue:t))
            precondition(getsockopt(pair[0],SOL_SOCKET,SO_RCVTIMEO,&t,&len)==0)
            precondition(result["status"]=="done" && t.tv_sec==(wait=="caller" ? 0:360))
            try client.close()
            precondition(!LocalLink.waiting(server))
            try server.close()
        }
        print("PASS caller-controlled CLI wait, bounded fallback and peer disconnect")
        let manager=FileManager.default
        let root=URL(fileURLWithPath:"/tmp").resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? manager.removeItem(at:root)}
        let file=root.appendingPathComponent("example.kdbx"),worker=URL(fileURLWithPath:arguments[1])
        let socket=root.appendingPathComponent("fixture.sock"),exe=root.appendingPathComponent("gh")
        let fixture="""
        #!/bin/sh
        [ "$GH_TOKEN" = "fictional-token" ] && [ "$GH_HOST" = "github.com" ] || exit 51
        [ "$1" = version ] && [ "$2" = 'arg with space' ] && [ "$#" = 2 ] || exit 52
        echo 'fixture only'
        """
        try fixture.write(to:exe,atomically:true,encoding:.utf8)
        try manager.setAttributes([.posixPermissions:0o700],ofItemAtPath:exe.path)
        let rule=try ToolRule(alias:"gh",allowExec:true).bindingProgram(exe.path)
        var api=Credential(provider:"GitHub",account:"demo account",fields:GitService.github.template)
        api.fields[0].value="fictional-token"
        let password=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:password),worker:worker)
        let original=Row(group:db.groups[0].id,title:"test entry",kind:"API Key",credential:api,tool:rule)
        let saved=try Store.run(Request(op:"edit",password:password,blob:db.blob,row:original),worker:worker)
        try saved.blob!.write(to:file)
        let m=Library()
        m.file=file;m.workerURL=worker
        precondition(m.resolveShortcut("gh")["mode"]==nil)
        m.touchEnabled=true
        precondition(m.resolveShortcut("gh")==["mode":"locked"] && m.resolveShortcut("absent")==["mode":"locked"])
        m.edgeActive=true
        precondition(!m.canReviewLocked)
        m.edgeActive=false
        let raw:Msg=["origin":"cove-cli","action":"shortcut","alias":"gh","argv":try ExecCommand(alias:"gh",argv:["gh","version","arg with space"]).encoded(),"shortcut":"cove","cwd":root.path]
        precondition(LockedRequest(raw)?.commandLine=="cove gh version 'arg with space'")
        for malformed in [["origin":"no"],["action":"cp"],["argv":"!"],["cwd":"relative"],["shortcut":"no"],["alias":"another"]]{
            precondition(LockedRequest(raw.merging(malformed){$1})==nil)
        }
        print("PASS locked aliases reveal no mapping, reject invalid frames and block concurrent requests")
        let initial=TouchRequest(title:"locked",symbol:"lock",subject:"one")
        let state=ReviewState(initial,locked:true)
        let first=state.scan!
        var granted=0,cleared=0
        state.resetTarget={cleared+=1}
        state.finish={if $0 == .once {granted+=1}}
        state.select(.permanent);state.complete(first,verified:true);state.allowOnce()
        precondition(granted==0 && !state.ended && state.scope == .once)
        var details=initial;details.command="target"
        state.loading(first);state.prepared(details,for:first)
        precondition(granted==0 && state.checkingTarget && state.scan==nil)
        state.pause();state.allowOnce();state.resume()
        let fresh=state.scan!
        precondition(cleared==1 && state.request.command.isEmpty && fresh !== first)
        state.loading(first);state.prepared(details,for:first);state.allowOnce()
        precondition(granted==0)
        state.loading(fresh);state.prepared(details,for:fresh);state.allowOnce();state.allowOnce()
        precondition(granted==1 && state.ended)
        let cancelled=ReviewState(initial,locked:true)
        let stale=cancelled.scan!
        cancelled.loading(stale);cancelled.cancel();cancelled.prepared(details,for:stale)
        precondition(cancelled.ended && !cancelled.checkingTarget)
        print("PASS fingerprint alone cannot approve, explicit once only, background reset and stale callback rejection")
        let disk=ApprovalDisk(file)
        var journal=try disk.load(password:password,worker:worker)
        let active=try Store.run(Request(op:"open",password:password,blob:saved.blob),worker:worker).rows[0]
        let sticky=try ApprovalEntry(row:active,rule:rule.resolved(root.path),op:"exec",args:["version","arg with space"],paths:["/bin/zsh"],scope:.permanent)
        journal.remember(sticky);try disk.save(journal);disk.finish()
        try LocalLink.start(socket){h in
            guard let msg=try? PipeIO.read(h,limit:32768),let caller=Caller(h) else{return}
            if msg["action"]=="resolve"{try? PipeIO.send(["mode":"locked"],h);return}
            guard let input=LockedRequest(msg) else{return}
            do{
                try PipeIO.send(["review":"fixture","decision":"pending"],h)
                precondition(!input.preview(caller).fields.contains{$0.value.contains("demo account")})
                let operation=try LockedOperation.prepare(input,caller:caller,file:file,worker:worker,password:password)
                let ready=operation.confirmation()
                let fields=ready.fields.map{$0.value}.joined(separator:" ")
                precondition(!ready.canRemember && fields.contains("demo account") && fields.contains("github.com"))
                precondition(!String(describing:ready).contains("fictional-token"))
                let arg=input.words.last
                if arg=="decline"{operation.decline()}
                if arg=="disk"{operation.disk.failBeforeWrite=true}
                if arg=="changed"{try Data([1]).write(to:file)}
                defer{if arg=="changed"{try? saved.blob!.write(to:file)}}
                _=try operation.deliver(h){arg != "stale" && Caller(h)==caller}
                precondition((try? operation.deliver(h){true})==nil)
            }catch{try? PipeIO.send(["error":"blocked"],h)}
        }
        func invoke(_ words:[String])async throws->(Int32,String){
            try await Task.detached{
                let child=Process(),out=Pipe()
                child.executableURL=URL(fileURLWithPath:arguments[0])
                child.currentDirectoryURL=root;child.arguments=[socket.path,"cove"]+words
                child.standardOutput=out;child.standardError=FileHandle.nullDevice
                try child.run();child.waitUntilExit()
                return (child.terminationStatus,String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self))
            }.value
        }
        for request in [["gh","version","arg with space"],["exec","gh","--","gh","version","arg with space"]]{
            let result=try await invoke(request)
            precondition(result.0==0 && result.1=="fixture only\n")
        }
        print("PASS signed CLI, isolated KDBX, alias and explicit exec, argument boundaries and one-shot delivery")
        for request in [["gh","auth","token"],["gh","decline"],["gh","stale"],["gh","changed"],["gh","disk"]]{
            let result=try await invoke(request)
            precondition(result.0==1 && result.1.isEmpty)
        }
        let history=try ApprovalDisk(file).inspect(password:password,worker:worker)
        precondition(history.grants.count==1 && history.grants[0].id==sticky.id)
        precondition(history.events.filter{$0.outcome == .allowed}.count==2)
        precondition(history.events.contains{$0.outcome == .denied} && history.events.contains{$0.outcome == .blocked})
        precondition(!String(describing:history.events).contains("arg with space"))
        precondition(!m.opened && m.password.isEmpty && m.bytes==nil && m.rows.isEmpty && m.engine==nil && m.approvalDisk==nil)
        print("PASS export rejection, decline, stale caller, changed vault, failed audit, redaction, no new grant or main session")
    }
}

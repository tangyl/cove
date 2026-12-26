import Foundation
@main struct QueueTests {
    static func command(_ path:String,_ args:[String],env:[String:String]=[:])throws->Process {
        let p=Process();p.executableURL=URL(fileURLWithPath:path);p.arguments=args;p.environment=env
        p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        try p.run();return p
    }
    static func agentTest(_ dir:URL)throws->Row {
        let path=dir.appendingPathComponent("testkey").path
        let gen=try command("/usr/bin/ssh-keygen",["-t","ed25519","-N","","-f",path]);gen.waitUntilExit();precondition(gen.terminationStatus==0)
        let key=try String(contentsOfFile:path,encoding:.utf8)
        let rule=ToolRule(alias:"sample")
        let row=Row(title:"Test SSH",secret:key,kind:"SSH 密钥",tool:rule)
        let socket=dir.appendingPathComponent("sock").path
        let agent=try command("/usr/bin/ssh-agent",["-D","-a",socket])
        defer{if agent.isRunning{agent.terminate()};agent.waitUntilExit()}
        for _ in 0..<100{if FileManager.default.fileExists(atPath:socket){break};usleep(20000)}
        let ok=try Tools.launch(row,rule,agent:socket,cwd:"")
        precondition(ok)
        let check=try command("/usr/bin/ssh-add",["-l"],env:["SSH_AUTH_SOCK":socket]);check.waitUntilExit()
        precondition(check.terminationStatus==0)
        let info=KeyInfo(key)!
        let before=try AgentInventory.fingerprints(socket)
        precondition(before==[info.fingerprint])
        let other=dir.appendingPathComponent("otherkey").path
        let gen2=try command("/usr/bin/ssh-keygen",["-t","ed25519","-N","","-f",other]);gen2.waitUntilExit()
        let add=try command("/usr/bin/ssh-add",[other],env:["SSH_AUTH_SOCK":socket]);add.waitUntilExit()
        let second=KeyInfo(try String(contentsOfFile:other,encoding:.utf8))!
        try AgentInventory.remove(info,socket:socket)
        let after=try AgentInventory.fingerprints(socket)
        precondition(after==[second.fingerprint])
        try AgentInventory.remove(second,socket:socket)
        let cleared=try AgentInventory.fingerprints(socket)
        precondition(cleared.isEmpty)
        print("PASS fingerprint lookup and selective removal")
        print("PASS temporary OpenSSH key, isolated ssh-agent")
        return row
    }
    @MainActor static func main()async throws{
        setbuf(stdout,nil);umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(100)
        let fm=FileManager.default,dir=URL(fileURLWithPath:"/tmp/q-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let psl=DomainRules.shared
        precondition(psl.domain("https://a.b.Example.co.uk:8443/x")=="example.co.uk")
        precondition(psl.domain("https://a.alice.github.io")=="alice.github.io")
        precondition(psl.domain("http://192.0.2.4:8080")=="192.0.2.4")
        precondition(psl.domain("https://a.www.ck")=="www.ck")
        precondition(psl.domain("https://a.b.example.com.cn")=="example.com.cn")
        print("PASS multi-level, private suffix, IP and exception grouping")
        var ssh=try agentTest(dir)
        let program=dir.appendingPathComponent("check")
        try "#!/bin/sh\n[ \"$FAKE_TOKEN\" = test-only ] && [ \"$#\" = 0 ] && [ -z \"$HOME\" ]\n".write(to:program,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:program.path)
        let rule=ToolRule(alias:"demo",project:dir.path,program:program.path,digest:try ToolRule.checksum(program.path))
        var api=Row(title:"Test API",user:"FAKE_TOKEN",secret:"test-only",kind:"API Key",tool:rule)
        precondition(rule.issue(api,others:[],cwd:"/") != nil)
        let ok=try Tools.launch(api,rule,agent:nil,cwd:dir.path)
        precondition(ok)
        let runtime=try VaultSession(worker),pw="Synthetic-"+UUID().uuidString
        let db=try runtime.request(Request(op:"create",password:pw))
        let path=dir.appendingPathComponent("test.kdbx")
        try db.blob!.write(to:path)
        let m=Library()
        m.file=path;m.opened=true;m.rows=db.rows;m.groups=db.groups;m.password=pw;m.bytes=db.blob
        m.workerURL=worker;m.engine=runtime;m.backupDirectory=dir.appendingPathComponent("backups")
        @MainActor func wait()async throws {
            for _ in 0..<1200 {
                if !m.savingChanges && !m.checking && !m.busy{return}
                try await Task.sleep(nanoseconds:20_000_000)
            }
            fatalError("write queue timed out")
        }
        func disk(_ u:URL)throws->Response {try Store.run(Request(op:"open",password:pw,blob:Store.read(u)),worker:worker)}
        m.perform("group",name:"Example")
        let group=m.scope
        let r=Row(group:group,title:"one",user:"alice",secret:"fictional",url:"https://git.example.com")
        m.perform("edit",row:r)
        precondition(m.savingChanges && !m.busy && m.rows.count==1)
        var first=m.rows[0];let a=first.id
        first.secret="replacement";m.perform("edit",row:first)
        m.perform("star",row:first)
        precondition(m.rows.first?.star==true)
        let second=Row(group:group,title:"two",user:"alice",secret:"fictional",url:"https://wiki.example.com")
        m.perform("edit",row:second)
        let b=m.chosen
        precondition(a != b && m.rows.count==2)
        m.filter("account");precondition(m.buckets.count==1 && m.buckets.first?.rows.count==2)
        try await Task.sleep(nanoseconds:290_000_000)
        precondition(m.savingChanges)
        m.perform("star",row:first);m.perform("star",row:first)
        api.group=group;ssh.group=group
        m.perform("edit",row:api);m.perform("edit",row:ssh)
        m.moveToTrash([b])
        m.filter("api");precondition(m.visible.count==1)
        m.filter("ssh");precondition(m.visible.count==1)
        try await wait()
        let check=try disk(path)
        precondition(check.rows.count==4 && check.groups.contains{$0.id==group})
        precondition(check.rows.contains{$0.id==a && $0.secret=="replacement" && $0.star && $0.history==1})
        precondition(check.rows.contains{$0.id==b && $0.bin})
        precondition(check.rows.contains{$0.tool==rule && $0.secret==api.secret})
        precondition(check.rows.contains{$0.kind==ssh.kind && $0.tool==ssh.tool && $0.secret==ssh.secret})
        try FileHandle(forWritingTo:program).truncate(atOffset:0)
        precondition(rule.issue(api,others:[],cwd:dir.path) != nil)
        print("PASS pinned API environment, project, program changes, mixed edits, references, stable IDs, history, favorite, tool roundtrip")
        let ext=try Store.run(Request(op:"star",password:pw,blob:m.bytes,row:first),worker:worker)
        first.secret="pending-edit";m.perform("edit",row:first)
        try ext.blob!.write(to:path,options:.atomic)
        try await wait()
        let current=try Store.read(path)
        precondition(m.stale && current==ext.blob && m.recoveryURL != nil)
        let recovered=try disk(m.recoveryURL!)
        precondition(recovered.rows.contains{$0.id==a && $0.secret=="pending-edit"})
        print("PASS external changes untouched and edited password recovered from independent encrypted copy")
    }
}

import AppKit
@main struct FeaturesTest {
    @MainActor static func main() async throws {
        umask(0o077);signal(SIGPIPE,SIG_IGN)
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:tmp)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),file=tmp.appendingPathComponent("demo.kdbx")
        let pw=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        try db.blob!.write(to:file)
        let group=db.groups[0].id
        let m=Library()
        m.opened=true;m.file=file;m.workerURL=worker;m.bytes=db.blob;m.password=pw;m.groups=db.groups;m.backupDirectory=tmp.appendingPathComponent("backups")
        @MainActor func wait()async throws{
            for _ in 0..<600{
                if !m.savingChanges && !m.checking {precondition(m.problem.isEmpty,m.problem);return}
                try await Task.sleep(for:.milliseconds(50))
            }
            fatalError("timeout")
        }
        var s=ServerInfo(address:"lab.example.org",port:2222)
        let command=try s.command("demo")
        precondition(command.contains("2222") && !command.contains("test-password"))
        for invalid in ["-bad","x;y","a\n","x$(id)","u@host","x y","a/dir",""]{
            var test=s;test.address=invalid
            precondition(!test.valid && (try? s.command(invalid))==nil)
        }
        s.transport="SFTP";s.address="2001:db8::1"
        let transfer=try s.command("demo")
        precondition(transfer.contains("demo@[2001:db8::1]"))
        print("PASS SSH/SFTP, IPv6, rejected malformed destinations")
        m.perform("edit",row:Row(group:group,title:"Directory",user:"demo",secret:"test-password"))
        let ldap=m.chosen
        m.perform("edit",row:Row(group:group,title:"Key",secret:try SSHKeyPair.generate().secret,kind:"SSH 密钥"))
        let key=m.chosen
        m.filter("server")
        for transport in ["SSH","SFTP","VNC","RDP","其他"]{
            s.transport=transport;s.port=ServerInfo.ports[transport]!;s.keyID=transport=="SSH" ? key:""
            m.perform("edit",row:Row(group:group,title:"Host",user:"demo",secret:transport=="RDP" ? "{REF:P@I:"+ldap.uppercased()+"}":"",kind:"服务器",server:s))
        }
        try await wait()
        precondition(m.visible.count==5 && m.visible.allSatisfy{!BrowserPolicy.matches($0,"https://lab.example.org")})
        m.byMachine=true
        precondition(m.buckets.count==1 && m.buckets.first?.rows.count==5)
        precondition(ServerInfo(address:"2001:0db8:0:0:0:0:0:1").machine=="2001:db8::1")
        let demo=Library();demo.filter("server");demo.byMachine=true
        demo.rows=[Row(id:"a",user:"alice",kind:"服务器",server:ServerInfo(address:"Lab.Example.org")),
                   Row(id:"b",user:"bob",kind:"服务器",server:ServerInfo(address:"lab.example.org.",transport:"RDP",port:3389,environment:"开发环境")),
                   Row(id:"c",user:"carol",kind:"服务器",server:ServerInfo(address:"lab2.example.org"))]
        precondition(demo.buckets.count==2 && demo.buckets[0].rows.count==2)
        demo.chosen="b";demo.marked=["b"];demo.collapsed=["lab.example.org"]
        demo.byMachine=false
        precondition(demo.buckets.count==2 && demo.buckets[0].id=="生产环境" && demo.selected?.id=="b" && demo.marked.isEmpty && demo.collapsed.isEmpty)
        demo.byMachine=true;demo.query="alice";precondition(demo.visible.count==1)
        print("PASS machine and environment grouping, case, IPv6, cross-protocol accounts, search")
        let ssh=m.visible.first{$0.server?.transport=="SSH"}!
        precondition(ssh.server?.keyID==key && m.resolved(m.visible.first{$0.server?.transport=="RDP"}!)=="test-password")
        m.moveToTrash([key]);precondition(!m.problem.isEmpty);m.problem=""
        m.moveToTrash([ldap]);precondition(!m.problem.isEmpty);m.problem=""
        print("PASS five protocols, shared host, LDAP, key reference, delete guard")
        m.filter("notes")
        var note=Row(group:group,title:"测试",notes:"# Memo\n第一版",kind:"安全笔记",pinned:true)
        m.draft=note;m.pendingNote=note
        precondition(m.flushNote());note.id=m.chosen
        note.notes="第二版 unique-text";m.pendingNote=note;precondition(m.flushNote())
        try await wait()
        precondition(m.visible.count==1 && m.visible.first?.pinned==true && m.draft != nil)
        m.query="unique-text";precondition(m.visible.count==1)
        note.guarded=true;m.pendingNote=note;precondition(m.flushNote())
        try await wait()
        m.filter("notes");m.query="unique-text";precondition(m.visible.isEmpty)
        let history=try Store.run(Request(op:"history",password:pw,blob:Store.read(file),ids:[note.id]),worker:worker).revisions!
        precondition(history.last?.notes=="# Memo\n第一版")
        note.notes=history.last!.notes;m.pendingNote=note
        m.lock();try await wait()
        let final=try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker)
        let saved=final.rows.first{$0.id==note.id}!
        precondition(saved.notes==note.notes && saved.protectedNote && saved.history==3 && !m.opened)
        let before=try Store.read(file)
        m.opened=true;m.password=pw;m.bytes=before;m.groups=final.groups;m.rows=final.rows;m.stale=true
        m.draft=saved;note.notes="recover only";m.pendingNote=note
        precondition(m.flushNote());m.draft=nil
        for _ in 0..<600 {if !m.savingChanges {break};try await Task.sleep(for:.milliseconds(50))}
        let after=try Store.read(file)
        precondition(before==after && m.recoveryURL != nil)
        let copy=try Store.run(Request(op:"open",password:pw,blob:Store.read(m.recoveryURL!)),worker:worker)
        precondition(copy.rows.first{$0.id==note.id}?.notes=="recover only")
        m.stale=true;m.hasCloudConflict=true;m.problem="";m.recoveryURL=nil
        let login=m.rows.first{$0.kind=="登录"}!
        m.draft=login
        var edited=login;edited.title="offline change"
        m.perform("edit",row:edited)
        for _ in 0..<600 {if !m.savingChanges {break};try await Task.sleep(for:.milliseconds(50))}
        let original=try Store.read(file)
        precondition(original==before && m.recoveryURL != nil)
        let offline=try Store.run(Request(op:"open",password:pw,blob:Store.read(m.recoveryURL!)),worker:worker)
        precondition(offline.rows.first{$0.id==login.id}?.title=="offline change")
        print("PASS iCloud conflict while editing, recovered login without overwriting main vault")
        print("PASS stale draft recovered separately, main file unchanged")
        print("PASS note queue, pin, full text, privacy, KDBX history, restore, lock flush")
    }
}

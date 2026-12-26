import AppKit
@main struct RecycleTest {
    @MainActor static func main() async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN)
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:temp)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),path=temp.appendingPathComponent("test.kdbx")
        let runtime=try VaultSession(worker)
        let pw="Synthetic-"+UUID().uuidString
        var db=try runtime.request(Request(op:"create",password:pw))
        let group=db.groups[1].id
        for i in 0..<4 {
            db=try runtime.request(Request(op:"edit",password:pw,blob:db.blob,row:Row(group:group,title:"demo-\(i)",user:i<2 ? "z":"a",secret:"test-only",url:i<2 ? "https://z.example.com":"https://a.example.org")))
        }
        try db.blob!.write(to:path)
        let m=Library()
        m.file=path;m.opened=true;m.rows=db.rows;m.groups=db.groups;m.password=pw;m.bytes=db.blob
        m.workerURL=worker;m.engine=runtime;m.backupDirectory=temp.appendingPathComponent("backups")
        let a=db.rows[0].id,b=db.rows[1].id,c=db.rows[2].id,d=db.rows[3].id
        func disk()throws->[Row] {
            try Store.run(Request(op:"open",password:pw,blob:Store.read(path)),worker:worker).rows
        }
        @MainActor func wait()async throws {
            for _ in 0..<1200 {
                if !m.savingChanges && !m.checking && !m.busy {return}
                try await Task.sleep(nanoseconds:20_000_000)
            }
            fatalError("queue did not drain")
        }
        let ties=[Row(id:"b",title:"same"),Row(id:"a",title:"same")]
        precondition(Library.sortedRows(ties).map{$0.id}==["a","b"])
        m.pick(a,command:true);m.pick(c,range:true)
        precondition(m.marked==[a,b,c])
        m.query="demo"
        precondition(m.marked.isEmpty)
        m.pick(a);m.pick(b);m.confirmTrash([a,b])
        precondition(m.selected?.id==c)
        m.moveToTrash([c]);precondition(m.selected?.id==d)
        m.undoTrash()
        try await wait()
        precondition(m.selected?.id==d)
        m.moveToTrash([d]);precondition(m.selected?.id==c)
        m.undoTrash()
        m.filter("bin");m.selecting=true;m.confirmTrash([a,b])
        precondition(m.visible.count==2)
        for row in m.visible {m.restoreRow(row)}
        try await wait()
        m.filter("account")
        precondition(m.visible.map{$0.id}==[c,d,a,b])
        m.moveToTrash([c])
        try await wait()
        precondition(m.visible.map{$0.id}==[d,a,b] && m.selected?.id==d)
        m.moveToTrash([d]);precondition(m.selected?.id==a)
        m.undoTrash()
        m.filter("bin");m.restoreRow(m.visible.first!)
        try await wait()
        m.filter("domain")
        precondition(m.buckets.count==2)
        m.selecting=true;m.toggleAll()
        let before=m.marked
        m.collapsed=[m.buckets.last!.id]
        m.confirmTrash(before)
        precondition(m.filtered.count==4)
        m.toggleAll()
        precondition(m.marked==Set(m.visible.map{$0.id}) && m.marked.count==2)
        m.confirmTrash(m.marked)
        precondition(m.visible.isEmpty && m.filtered.count==2)
        m.undoTrash()
        try await wait()
        m.filter("all")
        precondition(m.visible.count==4)
        print("PASS range, batch, search, last row, stable grouped order after commit, collapsed groups")
        let beforeUndo=try Store.read(path)
        let start=ProcessInfo.processInfo.systemUptime
        m.moveToTrash([a])
        precondition(m.visible.count==3 && m.savingChanges && !m.busy && m.selected?.id==b)
        print("Initial model update ms",(ProcessInfo.processInfo.systemUptime-start)*1000)
        m.undoTrash()
        try await wait()
        let baseline=try Store.read(path)
        precondition(m.visible.count==4 && baseline==beforeUndo)
        m.moveToTrash([a,b])
        try await Task.sleep(nanoseconds:300_000_000)
        precondition(m.savingChanges && m.visible.count==2)
        m.undoTrash()
        m.moveToTrash([c])
        m.query="demo-1"
        precondition(m.visible.count==1 && m.selected?.id==b)
        m.query=""
        try await wait()
        let after=try disk()
        precondition(after.filter{$0.bin}.map{$0.id}==[c] && after.first{$0.id==a}?.group==group && m.visible.count==3)
        print("PASS immediate undo, writes during save, search, original group, readback")
        m.moveToTrash([a])
        m.moveToTrash([b])
        try await wait()
        let batch=try disk()
        precondition(Set(batch.filter{$0.bin}.map{$0.id})==[a,b,c])
        m.undoTrash()
        try await wait()
        let back=try disk()
        precondition(Set(back.filter{$0.bin}.map{$0.id})==[a,c])
        print("PASS combined deletes, undo after commit")
        let prev=try Store.read(path)
        let external=try Store.run(Request(op:"star",password:pw,blob:prev,row:back.first{$0.id==d}),worker:worker)
        m.moveToTrash([d])
        try external.blob!.write(to:path,options:.atomic)
        try await wait()
        let actual=try Store.read(path)
        precondition(actual==external.blob && m.stale && !m.problem.isEmpty && m.visible.contains{$0.id==d})
        print("PASS external change preserved, optimistic deletion rolled back")
        try prev.write(to:path,options:.atomic);m.stale=false
        m.moveToTrash([b,d])
        m.lock()
        precondition(!m.opened && m.rows.isEmpty && m.password.isEmpty && m.savingChanges)
        try await wait()
        let locked=try disk()
        precondition(locked.count==4 && locked.allSatisfy{$0.bin} && m.rows.isEmpty && !m.opened)
        print("PASS immediate lock, disk save finished without unlocking")
    }
}

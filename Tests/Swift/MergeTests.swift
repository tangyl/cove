import AppKit
@main struct MergeTest {
    @MainActor static func main() async throws {
        umask(0o077);signal(SIGPIPE,SIG_IGN)
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:tmp)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),pw=UUID().uuidString
        let a=tmp.appendingPathComponent("a.kdbx"),b=tmp.appendingPathComponent("b.kdbx")
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        let added=try Store.run(Request(op:"edit",password:pw,blob:db.blob,row:Row(group:db.groups[0].id,title:"Test Note",notes:"Synthetic",kind:"安全笔记")),worker:worker)
        try db.blob!.write(to:a);try added.blob!.write(to:b)
        let m=Library();m.opened=true;m.file=a;m.workerURL=worker;m.password=pw
        m.bytes=db.blob;m.groups=db.groups;m.backupDirectory=tmp.appendingPathComponent("backups")
        @MainActor func wait()async throws{
            for _ in 0..<1200 {
                if m.mergeInput != nil || (!m.busy && !m.checking && !m.mergeWriting){return}
                try await Task.sleep(for:.milliseconds(25))
            }
            fatalError("timeout")
        }
        m.previewMerge(b);try await wait()
        guard let input=m.mergeInput else{fatalError(m.problem)}
        precondition(input.plan.added==1 && input.plan.conflicts.isEmpty)
        m.cancelMerge()
        let original=try Store.read(a)
        precondition(original==db.blob)
        try db.blob!.write(to:b,options:.atomic)
        do{try input.commit(added.blob!,backups:m.backupDirectory);fatalError("accepted changed source")}catch Failure.conflict{}
        try added.blob!.write(to:b,options:.atomic)
        try added.blob!.write(to:a,options:.atomic)
        do{try input.commit(added.blob!,backups:m.backupDirectory);fatalError("accepted changed primary")}catch Failure.conflict{}
        try db.blob!.write(to:a,options:.atomic)
        m.previewMerge(b);try await wait()
        let preview=m.mergeInput!
        m.applyMerge(preview,choices:[:]);try await wait()
        let dir=m.backupDirectory.appendingPathComponent("Merge/"+preview.id.uuidString)
        let main=try Store.read(dir.appendingPathComponent("Main.kdbx"))
        let other=try Store.read(dir.appendingPathComponent("Other.kdbx"))
        let copy=try Store.read(b)
        precondition(main==db.blob && other==added.blob && copy==other)
        let result=try Store.run(Request(op:"open",password:pw,blob:Store.read(a)),worker:worker)
        precondition(result.rows.count==1 && result.rows[0].notes=="Synthetic" && m.rows==result.rows && !m.stale)
        let originalNote=result.rows[0]
        var newer=originalNote;newer.notes="mobile change"
        let mobile=try Store.run(Request(op:"edit",password:pw,blob:m.bytes,row:newer),worker:worker)
        try mobile.blob!.write(to:b,options:.atomic)
        let version=CloudVersion(simulated:b)
        m.filter("notes");m.query="Test";m.chosen=originalNote.id
        m.draft=originalNote;m.handleCloudConflict([version])
        precondition(!m.busy && m.seenVersions.isEmpty)
        m.draft=nil;m.selecting=true;m.handleCloudConflict([version])
        precondition(!m.busy && m.seenVersions.isEmpty)
        m.selecting=false;m.edgeActive=true;m.handleCloudConflict([version])
        precondition(!m.busy && m.seenVersions.isEmpty)
        m.edgeActive=false;m.handleCloudConflict([version])
        precondition(m.busy && m.seenVersions.count==1)
        try await wait()
        precondition(m.mergeInput==nil && !m.stale && m.rows[0].notes=="mobile change")
        precondition(m.scope=="notes" && m.query=="Test" && m.selected?.id==originalNote.id)
        print("PASS auto applied without sheet, retained selection, deferred during edit, selection and approval")
        var concurrent=originalNote;concurrent.notes="other change"
        let sibling=try Store.run(Request(op:"edit",password:pw,blob:added.blob,row:concurrent),worker:worker)
        let mixed=try Store.run(Request(op:"edit",password:pw,blob:sibling.blob,row:Row(group:db.groups[0].id,title:"Independent",kind:"安全笔记")),worker:worker)
        try mixed.blob!.write(to:b,options:.atomic)
        let before=try Store.read(a)
        m.handleCloudConflict([version]);try await wait()
        guard let selection=m.mergeInput else{fatalError(m.problem)}
        precondition(selection.automatic && selection.plan.conflicts.count==1 && selection.plan.added==1)
        m.applyMerge(selection,choices:[:]);precondition(!m.mergeWriting && m.mergeInput != nil)
        m.cancelMerge();m.handleCloudConflict([version])
        let unchanged=try Store.read(a)
        precondition(!m.busy && m.mergeInput==nil && unchanged==before)
        m.seenVersions=[];m.handleCloudConflict([version]);try await wait()
        m.applyMerge(m.mergeInput!,choices:[originalNote.id:"remote"]);try await wait()
        precondition(m.rows.count==2 && m.rows.first{$0.id==originalNote.id}?.notes=="other change")
        m.handleCloudConflict([version]);m.lock()
        try await Task.sleep(for:.seconds(2))
        precondition(!m.opened && m.mergeInput==nil && !m.mergeWriting && m.rows.isEmpty)
        print("PASS mixed conflicts, required choices, defer without repeated popup, lock")
        print("PASS preview, cancel, concurrent modifications refused, both backups verified, source preserved, disk readback")
    }
}

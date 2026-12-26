import Foundation
@main struct Test {
 static func main()throws{
    let fm=FileManager.default,dir=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer{try? fm.removeItem(at:dir)}
    let file=dir.appendingPathComponent("test.kdbx"),body=Data("test".utf8)
    let archive=VaultBackups(root:dir,file:file)
    try Store.commit(body,at:file,previous:nil,backupDir:dir)
    try archive.snapshot(body)
    try Store.commit(body,at:file,previous:body,backupDir:dir)
    let found=try archive.list()
    precondition(found.count==2 && found.filter{$0.manual}.count==1)
    let now=Calendar.current.startOfDay(for:Date()).addingTimeInterval(43200)
    func old(_ days:Int,_ manual:Bool=false)->BackupItem{
        let path=archive.folder.appendingPathComponent("2026-12-24T12-00-00Z-"+UUID().uuidString+".kdbx")
        return BackupItem(url:path,date:now.addingTimeInterval(-86400*Double(days)),size:100,number:1,manual:manual)
    }
    let history=[old(0),old(0),old(2),old(2),old(60),old(60),old(500),old(500,true)]
    precondition(archive.candidates(history,now:now).count==3)
    precondition(archive.candidates([old(500)],now:now).isEmpty)
    let foreign=dir.appendingPathComponent("foreign.kdbx")
    try fm.createSymbolicLink(at:archive.folder.appendingPathComponent("link.kdbx"),withDestinationURL:file)
    try body.write(to:foreign)
    let after=try archive.list()
    precondition(after.count==2)
    do{try archive.rotate([found.first!]);fatalError()}catch Failure.conflict{}
    precondition(VaultBackups.warning(47*1048576)==nil && VaultBackups.warning(48*1048576) != nil && VaultBackups.warning(58*1048576)!.contains("90%"))
    let worker=URL(fileURLWithPath:CommandLine.arguments[1]),pw=UUID().uuidString
    let empty=try Store.run(Request(op:"create",password:pw),worker:worker)
    let initial=Row(group:empty.groups[0].id,title:"Demo",secret:"original")
    let backup=try Store.run(Request(op:"edit",password:pw,blob:empty.blob,row:initial),worker:worker)
    var row=backup.rows[0];row.secret="edited"
    let updated=try Store.run(Request(op:"edit",password:pw,blob:backup.blob,row:row),worker:worker)
    let comparison=try Store.run(Request(op:"inspectBackup",password:pw,blob:updated.blob,other:backup.blob),worker:worker)
    precondition(comparison.checked==1 && comparison.damaged==0 && comparison.differences?.first?.id==row.id)
    try Store.commit(updated.blob!,at:file,previous:body,backupDir:dir)
    let restored=try Store.run(Request(op:"recoverEntry",password:pw,blob:updated.blob,ids:[row.id],other:backup.blob),worker:worker)
    try Store.commit(restored.blob!,at:file,previous:updated.blob,backupDir:dir)
    let opened=try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker)
    precondition(opened.rows[0].secret=="original")
    let snapshots=try archive.list()
    precondition(snapshots.contains{(try? Data(contentsOf:$0.url))==updated.blob})
    print("PASS backup diff, recovery, independent disk readback, rollback snapshot")
    print("PASS snapshot, eligibility, manual protection, symlink exclusion, stale approval refusal, thresholds")
 }
}

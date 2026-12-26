import Foundation
@main struct Test {
 static func main()throws {
    umask(0o077)
    let fm=FileManager.default,u=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:u,withIntermediateDirectories:true)
    defer {try? fm.removeItem(at:u)}
    let worker=URL(fileURLWithPath:CommandLine.arguments[1]),file=u.appendingPathComponent("test.kdbx")
    let pw="Demo-"+UUID().uuidString
    let db=try Store.run(Request(op:"create",password:pw),worker:worker)
    try Store.commit(db.blob!,at:file,previous:nil)
    let original=try Store.read(file)
    let item=Row(group:db.groups[0].id,title:"测试",secret:"fictional",notes:String(repeating:"示例",count:20000))
    let changed=try Store.run(Request(op:"edit",password:pw,blob:original,row:item),worker:worker)
    try Store.commit(changed.blob!,at:file,previous:original,backupDir:u)
    let opened=try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker)
    precondition(opened.rows[0].notes==item.notes)
    do {try Store.commit(original,at:file,previous:original,backupDir:u);fatalError()}catch Failure.conflict{}
    do {try Store.commit(original,at:file,previous:nil,backupDir:u);fatalError()}catch Failure.conflict{}
    let data=try Store.read(file)
    precondition(data==changed.blob)
    print("Swift worker, backup, readback and conflict checks passed")
 }
}

import AppKit
@main struct QuitTest {
 @MainActor static func main()throws{
    signal(SIGPIPE,SIG_IGN);umask(0o077);alarm(25)
    let lib=Library()
    let root=URL(fileURLWithPath:CommandLine.arguments[1])
    let db=root.appendingPathComponent("quit.kdbx")
    let pw="Demo-quit-exercise"
    let worker=URL(fileURLWithPath:CommandLine.arguments[2])
    if CommandLine.arguments.count==4 {
        let resp=try Store.run(Request(op:"open",password:pw,blob:Store.read(db)),worker:worker)
        precondition(resp.rows.count==1 && resp.rows[0].bin)
        print("PASS macOS normal termination waited for verified disk commit")
        return
    }
    let app=NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate=QuitGuard();app.delegate=delegate;delegate.library=lib
    let runtime=try VaultSession(worker)
    let base=try runtime.request(Request(op:"create",password:pw))
    let r=try runtime.request(Request(op:"edit",password:pw,blob:base.blob,row:Row(group:base.groups[0].id,title:"test",secret:"demo")))
    try r.blob!.write(to:db)
    lib.file=db;lib.password=pw;lib.bytes=r.blob;lib.engine=runtime;lib.opened=true;lib.groups=r.groups;lib.rows=r.rows
    lib.workerURL=worker;lib.backupDirectory=root.appendingPathComponent("bak")
    DispatchQueue.main.asyncAfter(deadline:.now()+0.15){
        lib.moveToTrash([r.rows[0].id])
        precondition(lib.savingChanges)
        app.terminate(nil)
    }
    withExtendedLifetime(delegate){app.run()}
 }
}

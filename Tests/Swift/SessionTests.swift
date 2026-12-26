import Foundation
@main struct SessionTest {
 static func main()throws{
    umask(0o077);signal(SIGPIPE,SIG_IGN)
    let worker=URL(fileURLWithPath:CommandLine.arguments[1])
    let runtime=try VaultSession(worker);defer{runtime.close()}
    let pw="Demo-"+UUID().uuidString
    let a=try runtime.request(Request(op:"create",password:pw))
    let group=a.groups.first!.id
    let b=try runtime.request(Request(op:"edit",password:pw,blob:a.blob,row:Row(group:group,title:"A",secret:"fictional")))
    let c=try runtime.request(Request(op:"edit",password:pw,blob:b.blob,row:Row(group:group,title:"B",secret:"fictional2")))
    let d=try runtime.request(Request(op:"batch",password:pw,blob:c.blob,ids:c.rows.map{$0.id}))
    precondition(d.rows.count==2 && d.rows.allSatisfy{$0.bin})
    let restored=try runtime.request(Request(op:"restore",password:pw,blob:d.blob,row:d.rows[0]))
    precondition(restored.rows.filter{$0.bin}.count==1)
    let reopened=try Store.run(Request(op:"open",password:pw,blob:restored.blob),worker:worker)
    precondition(reopened.rows==restored.rows)
    print("Batch, restore and independent readback OK")
    if CommandLine.arguments.count>2 {
        let test=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))
        let sample="Example123456!"
        let opened=try runtime.request(Request(op:"open",password:sample,blob:test))
        let start=Date()
        let changed=try runtime.request(Request(op:"trash",password:sample,blob:test,row:opened.rows[0]))
        precondition(changed.rows.first?.bin==true)
        print("Synthetic KDBX3 deletion seconds",Date().timeIntervalSince(start))
    }
 }
}

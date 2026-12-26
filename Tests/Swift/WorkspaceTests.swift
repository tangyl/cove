import Foundation
import CryptoKit

@main struct WorkspaceTests{
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN)
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let file=dir.appendingPathComponent("demo.kdbx"),worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let pw=UUID().uuidString
        let engine=try VaultSession(worker)
        let seed=try engine.request(Request(op:"create",password:pw))
        let root=seed.groups[0].id
        let db=try engine.request(Request(op:"edit",password:pw,blob:seed.blob,row:Row(group:root,title:"original",user:"alex",secret:"example",url:"https://demo.example.com")))
        let bytes=db.blob!
        try bytes.write(to:file)
        func open()throws->LocalStore{try LocalStore.open(file:file,rootID:root,password:pw,worker:worker)}
        let m=Library()
        m.file=file;m.workerURL=worker;m.opened=true;m.password=pw;m.bytes=bytes;m.groups=db.groups;m.rows=db.rows
        m.backupDirectory=dir.appendingPathComponent("backups")
        let disk=try open()
        m.readLocalState(disk)
        let secret=UUID().uuidString
        var item=db.rows[0];item.secret=secret
        m.draft=item;m.stageDraft(EditorSnapshot(item))
        precondition(!m.draftWarning && m.draftID != nil)
        let draft=m.draftID!
        let run=SaveRun(m,file:file,worker:worker,previous:bytes)
        try run.stage([Mutation(op:"edit",row:item)])
        _=run.takeBatch()
        var starred=item;starred.star=true
        try run.stage([Mutation(op:"star",row:starred)])
        m.lock()
        precondition(m.local==nil && m.pendingItems.isEmpty && m.rows.isEmpty)
        for f in try fm.contentsOfDirectory(at:disk.root,includingPropertiesForKeys:nil){
            let data=try Data(contentsOf:f)
            precondition(data.range(of:Data(secret.utf8))==nil)
        }
        let again=try open()
        precondition((try? LocalStore.open(file:file,rootID:root,password:"incorrect",worker:worker))==nil)
        let entries=try again.pending()
        precondition(entries.count==2)
        let recovered=try again.read(draft.uuidString+".draft.sealed",as:EditorSnapshot.self)
        precondition(recovered.row==item)
        let other=try again.materialize(run.logID,password:pw,worker:worker)
        let copy=try Store.run(Request(op:"open",password:pw,blob:Store.read(other)),worker:worker)
        let main=try Store.read(file)
        precondition(copy.rows[0].secret==secret && copy.rows[0].star && main==bytes)
        let corrupt=again.url(draft.uuidString+".draft.sealed")
        var raw=try Data(contentsOf:corrupt);raw[0] ^= 1;try raw.write(to:corrupt)
        precondition((try? again.read(corrupt.lastPathComponent,as:EditorSnapshot.self))==nil)
        try again.retire(draft,kind:"draft");try again.retire(run.logID,kind:"edits")
        print("PASS encrypted draft, reopen, interrupted batches, isolated rebuild, tamper refusal")
        m.opened=true;m.password=pw;m.bytes=bytes;m.groups=db.groups;m.rows=db.rows;m.readLocalState(again)
        m.filter("domain");m.query="alex";m.chosen=item.id;m.listOffset=220;m.filter("server")
        m.navigate(forward:false)
        precondition(m.scope=="domain" && m.query=="alex" && m.selected?.id==item.id && m.restoreOffset==220)
        m.navigate(forward:true)
        precondition(m.scope=="server")
        m.draft=item;m.stageDraft(EditorSnapshot(item))
        m.perform("edit",row:item)
        precondition(m.pendingWrites==1 && m.draftID==nil && m.savingChanges)
        for _ in 0..<800 where m.savingChanges{try await Task.sleep(for:.milliseconds(25))}
        let remaining=try again.pending()
        precondition(!m.savingChanges && remaining.isEmpty && m.activity.saved != nil && m.pendingWrites==0)
        print("PASS navigation, commit acknowledgement, journal retirement")
        @MainActor func wait()async throws{
            for _ in 0..<1200 {
                if !m.savingChanges && !m.busy && !m.checking{return}
                try await Task.sleep(for:.milliseconds(25))
            }
            fatalError("background save timeout")
        }
        try await wait()
        var twin=m.rows[0];twin.id="";twin.title="duplicate";twin.tags=["copy"]
        m.perform("edit",row:twin);try await wait()
        let duplicates=DuplicateSet.find(m.rows)
        precondition(duplicates.count==1 && duplicates[0].rows.count==2)
        var wrong=twin;wrong.id="bad";wrong.secret="wrong"
        precondition(m.duplicateIssue(item,wrong) != nil)
        m.filter("all")
        let ids=Set(m.visible.map{$0.id})
        for (choice,value) in [(BatchChoice.tag,"demo"),(.group,m.groups[1].id),(.star,"")]{
            m.selecting=true;m.toggleAll()
            m.batchUpdate(choice,ids:ids,value:value)
            precondition(m.savingChanges && !m.selecting)
        }
        try await wait()
        precondition(m.rows.count==2 && m.rows.allSatisfy{$0.tags.contains("demo") && $0.star && $0.group==m.groups[1].id && $0.secret==secret})
        let keep=m.activeRow(item.id)!,twinItem=m.rows.first{$0.id != keep.id}!
        m.combine(keep,twinItem)
        try await wait()
        let combined=try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker)
        precondition(combined.rows.first{$0.id==keep.id}?.tags.contains("copy")==true && combined.rows.first{$0.id==twinItem.id}?.bin==true)
        print("PASS metadata-only batch, duplicate preview, credential mismatch, merge and recycle readback")
        var api=Row(id:"test",title:"Test service",user:secret,secret:secret,notes:secret,otp:secret,kind:"API Key",credential:Credential(provider:"单密钥"))
        let q=Diagnostics.search("service",in:[api])
        precondition(q.contains(api.title) && !q.contains(secret) && !Diagnostics.search(secret,in:[api]).contains(api.title))
        var usage=LocalActivity();usage.since=Date().addingTimeInterval(-91*86400)
        precondition(usage.warning(api) != nil)
        usage.issued[api.id]=Date()
        precondition(usage.warning(api)==nil)
        api.credential?.expires=1
        precondition(usage.warning(api)=="已过期")
        m.agentUntil["test"]=360
        precondition(m.agentLabel("test",now:240).contains("2:00") && m.agentLabel("test",now:400).contains("未知"))
        let rule=try ToolRule(alias:"demo").bindingProgram("/usr/bin/true")
        let bound=try rule.replacement()
        precondition(rule==bound && Diagnostics.bindings([rule]).contains("0 项待复核"))
        print("PASS CLI metadata, usage dates, expiry precedence, SSH countdown and binding refresh")
        m.filter("all")
        m.typeQuery("original")
        precondition(!m.lookingUp && m.visible.map{$0.id}==[keep.id])
        m.typeQuery("")
        m.rows=(0..<10000).map{n in Row(id:String(n),group:root,title:"登录 "+String(n),user:"user"+String(n%100),secret:secret,url:"https://svc"+String(n)+".example.org")}
        let stamp=ProcessInfo.processInfo.systemUptime
        m.typeQuery("user9")
        while m.lookingUp{try await Task.sleep(for:.milliseconds(2))}
        precondition(m.visible.count==1100)
        let cost=ProcessInfo.processInfo.systemUptime-stamp
        let warm=ProcessInfo.processInfo.systemUptime
        m.typeQuery("user9 svc999")
        while m.lookingUp{try await Task.sleep(for:.milliseconds(2))}
        precondition(!m.visible.isEmpty && m.visible.allSatisfy{$0.user.hasPrefix("user9") && $0.url.contains("svc999")})
        let elapsed=ProcessInfo.processInfo.systemUptime-warm
        m.typeQuery("user2");m.typeQuery(secret)
        while m.lookingUp{try await Task.sleep(for:.milliseconds(2))}
        precondition(m.visible.isEmpty)
        m.typeQuery("svc9");m.lock()
        try await Task.sleep(for:.milliseconds(60))
        precondition(!m.lookingUp && m.visible.isEmpty && m.listCache.index==nil && m.past.isEmpty)
        print("PASS 10000 rows, async index cold",Int(cost*1000),"ms; narrowing",Int(elapsed*1000),"ms; stale query and lock cancellation")

        let fresh=try LocalStore.startFresh(file:file,rootID:root,password:pw,worker:worker)
        let archived=try fm.contentsOfDirectory(atPath:fresh.root.deletingLastPathComponent().path).filter{$0.contains(".archive-")}
        precondition(archived.count==1 && fresh.root==disk.root)
        let client=Library()
        client.file=file;client.workerURL=worker;client.backupDirectory=m.backupDirectory
        let beforePref=UserDefaults.standard.object(forKey:"last")
        defer{UserDefaults.standard.set(beforePref,forKey:"last")}
        client.perform("open",pw:pw)
        for _ in 0..<800 where client.busy{try await Task.sleep(for:.milliseconds(25))}
        precondition(client.opened && client.local != nil && client.localWarning.isEmpty)
        let original=client.rows.first{!$0.bin}!
        client.draft=original
        client.stageDraft(EditorSnapshot(original))
        client.lock()
        client.perform("open",pw:pw)
        for _ in 0..<800 where client.busy{try await Task.sleep(for:.milliseconds(25))}
        precondition(client.pendingItems.count==1 && client.pendingItems[0].kind=="draft")
        await client.resume(client.pendingItems[0])
        precondition(client.draft?.id==original.id && client.resuming?.row==original)
        client.finishDraft();client.lock()
        print("PASS full unlock, locked draft discovery, resume, old key rejection and profile archiving")
    }
}

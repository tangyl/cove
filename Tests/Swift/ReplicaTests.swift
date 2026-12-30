import AppKit

@main struct ReplicaTests {
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);setbuf(stdout,nil);alarm(155)
        let fm=FileManager.default
        let tmp=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:tmp)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),pw=UUID().uuidString
        let file=tmp.appendingPathComponent("simulated-cloud-a.kdbx")
        let copy=VaultReplica.forFile(file)!
        let backups=tmp.appendingPathComponent("Backups")
        precondition(VaultReplica.forFile(tmp.appendingPathComponent("ordinary.kdbx"))==nil)
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        func insert(_ blob:Data,_ name:String)throws->Response{
            try Store.run(Request(op:"edit",password:pw,blob:blob,row:Row(group:db.groups[0].id,title:name,notes:"synthetic-private-contents",kind:"安全笔记")),worker:worker)
        }
        let initial=try insert(db.blob!,"Shared")
        let original=initial.blob!
        try original.write(to:file)
        let m=Library();m.workerURL=worker;m.backupDirectory=backups;m.file=file
        @MainActor func wait()async throws{
            for _ in 0..<1600 {
                if m.mergeInput != nil || (!m.busy && !m.savingChanges && !m.checking && !m.mergeWriting){return}
                try await Task.sleep(for:.milliseconds(20))
            }
            fatalError("timeout")
        }
        @MainActor func unlock(cloud:Bool=false)async throws{
            m.perform("open",pw:pw,fromCloud:cloud)
            try await wait()
            precondition(m.opened && m.replica==copy,"open: "+m.problem)
        }
        @MainActor func reconcile()async throws{
            m.networkAvailable=true;m.refreshCloud(manual:true);try await wait()
        }
        @MainActor func edit(_ row:Row)async throws{
            m.perform("edit",row:row)
            try await wait()
            precondition(m.problem.isEmpty,"edit: "+m.problem)
        }
        try await unlock()
        let seeded=try copy.read()
        precondition(m.replicaReady && seeded?.base==original && !copy.hasPending && m.unlockReport.contains("iCloud"))
        let perms=try fm.attributesOfItem(atPath:copy.base.path)[.posixPermissions] as! NSNumber
        precondition(perms.intValue==0o600)
        print("PASS cold start after verified open, private encrypted replica, ordinary files bypassed")
        m.lock()
        try fm.removeItem(at:file)
        m.networkAvailable=false
        try await unlock()
        precondition(m.unlockReport.contains("本机副本") && m.rows.count==1 && !m.replicaReady)
        print("PASS source absent, no iCloud dependency · "+m.unlockReport)
        let localNote=Row(group:db.groups[0].id,title:"Local",notes:"offline-only",kind:"安全笔记")
        try await edit(localNote)
        let localBytes=m.bytes!
        precondition(m.replicaPending && !m.replicaReady && copy.hasPending && !fm.fileExists(atPath:file.path))
        precondition(localBytes.range(of:Data("offline-only".utf8))==nil)
        m.lock()
        try await unlock()
        precondition(m.bytes==localBytes && m.replicaPending && m.rows.count==2)
        try await reconcile()
        precondition(!m.replicaReady && !fm.fileExists(atPath:file.path))
        try original.write(to:file)
        do{_=try Store.readForAccess(file);fatalError("pending access")}catch Failure.conflict{}
        try await reconcile()
        let after=try Store.read(file)
        precondition(after==localBytes && !copy.hasPending && m.replicaReady && !m.replicaPending)
        print("PASS offline edits, lock and reopen, blocked release, missing cloud never recreated, reconnect and compare-and-swap")
        m.networkAvailable=false
        try await edit(Row(group:db.groups[0].id,title:"Locked relay",notes:"local",kind:"安全笔记"))
        let ticketed=m.bytes!
        m.lock()
        precondition(m.encryptedUpload != nil && m.bytes==nil && m.password.isEmpty && m.rows.isEmpty)
        m.networkAvailable=true;m.resumeEncryptedUpload()
        for _ in 0..<300 where m.sendingCiphertext{try await Task.sleep(for:.milliseconds(10))}
        let delivered=try Store.read(file)
        precondition(delivered==ticketed && !m.opened && !m.sendingCiphertext && m.encryptedUpload==nil && !copy.hasPending)
        print("PASS locked reconnect transfers the saved ciphertext only, without a master or an open vault")
        try await unlock()
        let newer=try insert(delivered,"Remote")
        try newer.blob!.write(to:file,options:.atomic)
        m.draft=m.rows[0]
        try await reconcile()
        precondition(m.bytes==delivered && !m.replicaReady)
        m.draft=nil
        try await reconcile()
        let pulled=try copy.current()
        precondition(m.replicaReady && pulled==newer.blob && m.rows.count==4 && m.bytes==pulled)
        print("PASS remote update deferred during editing, verified pull without restart")
        m.networkAvailable=false
        try await edit(Row(group:db.groups[0].id,title:"Offline A",notes:"first",kind:"安全笔记"))
        let second=try insert(pulled,"Device B")
        try second.blob!.write(to:file,options:.atomic)
        m.lock();m.networkAvailable=true;m.resumeEncryptedUpload()
        for _ in 0..<300 where m.sendingCiphertext{try await Task.sleep(for:.milliseconds(10))}
        let stillRemote=try Store.read(file)
        precondition(stillRemote==second.blob && copy.hasPending && m.encryptedUpload==nil && !m.opened)
        print("PASS locked upload defers a divergent cloud version until unlock")
        try await unlock()
        precondition(m.rows.count==6 && m.replicaReady && !m.stale && !copy.hasPending,"merge: "+m.cloud+" "+m.problem)
        let merged=try Store.read(file)
        precondition(merged==m.bytes && merged != second.blob)
        print("PASS two offline branches merged automatically, checked disk and replica")
        m.networkAvailable=false
        var entry=m.rows.first{$0.title=="Shared"}!
        entry.notes="edit on A"
        try await edit(entry)
        entry.notes="edit on B"
        let changed=try Store.run(Request(op:"edit",password:pw,blob:merged,row:entry),worker:worker)
        try changed.blob!.write(to:file,options:.atomic)
        try await reconcile()
        precondition(m.mergeInput?.plan.conflicts.count==1 && m.replicaConflict && !m.replicaReady)
        m.cancelMerge()
        m.refreshCloud();try await wait()
        precondition(m.mergeDeferred && m.mergeInput==nil && copy.hasPending)
        try await reconcile()
        guard let input=m.mergeInput else{fatalError("missing conflict")}
        m.applyMerge(input,choices:[entry.id:"remote"])
        try await wait()
        precondition(m.replicaReady && !m.replicaConflict && m.rows.first{$0.id==entry.id}?.notes=="edit on A")
        print("PASS same-entry conflict, deferred choice, explicit local selection and original snapshots")
        let agreed=m.bytes!
        let changedID=m.rows.first{$0.title=="Device B"}!.id
        let removal=try Store.run(Request(op:"queue",password:pw,blob:agreed,changes:[Mutation(op:"moves",moves:[changedID:""])]),worker:worker)
        m.networkAvailable=false
        try await edit(Row(group:db.groups[0].id,title:"Independent",notes:"still here",kind:"安全笔记"))
        try removal.blob!.write(to:file,options:.atomic)
        try await reconcile()
        precondition(m.replicaReady && m.mergeInput==nil && m.rows.first{$0.id==changedID}?.bin==true)
        var update=try Store.run(Request(op:"open",password:pw,blob:agreed),worker:worker).rows.first{$0.id==changedID}!
        update.notes="competing edit"
        let concurrent=try Store.run(Request(op:"edit",password:pw,blob:agreed,row:update),worker:worker)
        let review=try Store.run(Request(op:"mergePreview",password:pw,blob:removal.blob,other:concurrent.blob,basis:agreed),worker:worker)
        precondition(review.plan?.conflicts.map{$0.id}==[changedID])
        print("PASS three-way remote trash beats unchanged entry, edit versus trash requires review")
        let good=m.bytes!
        let unrelated=try Store.run(Request(op:"create",password:pw),worker:worker)
        try unrelated.blob!.write(to:file,options:.atomic)
        try await reconcile()
        precondition(m.reloadFailed && !m.replicaReady && m.stale && m.bytes==good)
        let retained=try copy.current()
        precondition(retained==good)
        try good.write(to:file,options:.atomic)
        try await reconcile()
        precondition(m.replicaReady && !m.stale)
        print("PASS replaced root rejected, both originals retained, manual recheck")
        m.lock()
        try copy.save(original,previous:good,backups:backups)
        let inFlight=try copy.read()!
        try copy.save(localBytes,previous:original,backups:backups)
        try copy.acknowledge(original,from:inFlight)
        let advanced=try copy.read()!
        precondition(advanced.base==original && advanced.pending==localBytes)
        do{try copy.seed(original,replacing:advanced);fatalError("pending lost")}catch Failure.conflict{}
        do{try copy.save(merged,previous:original,backups:backups);fatalError("stale write")}catch Failure.conflict{}
        precondition(advanced.action(remote:localBytes) == .equal)
        try copy.acknowledge(localBytes,from:advanced)
        try fm.createSymbolicLink(at:copy.pending,withDestinationURL:copy.base)
        do{_=try copy.read();fatalError("link followed")}catch{}
        print("PASS concurrent local edits during upload, crash recovery, stale write and symlink refusal")
        try fm.removeItem(at:copy.pending)
        let replacement=UUID().uuidString
        let rotated=try Store.run(Request(op:"create",password:replacement),worker:worker)
        try rotated.blob!.write(to:file,options:.atomic)
        try await unlock()
        precondition(m.reloadFailed && !m.replicaReady && m.bytes==localBytes)
        m.lock()
        m.perform("open",pw:replacement,fromCloud:true)
        try await wait()
        precondition(m.opened && m.replicaReady && m.bytes==rotated.blob)
        let checked=try copy.current()
        precondition(checked==rotated.blob)
        print("PASS password change blocks external calls, explicit verified cloud reopen replaces only clean cache")
        m.lock()
        try copy.save(localBytes,previous:checked,backups:backups)
        m.perform("open",pw:replacement,fromCloud:true)
        try await wait()
        precondition(!m.opened && copy.hasPending)
        print("PASS explicit reopen cannot discard a pending revision")
    }
}

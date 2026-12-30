import AppKit

extension Library {
    var replicaReady:Bool{
        if sendingCiphertext{return false}
        if let replica{return networkAvailable && replicaVerified && !replicaPending && !replicaConflict && !replica.hasPending}
        guard let file,let cache=VaultReplica.forFile(file) else{return true}
        return !opened && networkAvailable && !cache.hasPending
    }
    var syncRestriction:String{"本机副本尚未与 iCloud 核对。请在 Cove 检查同步后重试。"}
    func markReplicaSaved(){
        guard replica != nil else{return}
        replicaPending=true;replicaVerified=false
        cloud="本机已保存 · 待同步"
    }
    private var mayAdopt:Bool{
        canMerge && !managingBackups && !managingApprovals && !showWorkspace && !duplicatesOpen && !batchOpen &&
        pendingNote==nil && NSApp?.modalWindow==nil && NSApp?.mainWindow?.attachedSheet==nil
    }
    private func offline(_ reason:String){
        replicaVerified=false
        let next=(replicaPending ? "本机待同步 · ":"本机副本 · ")+reason
        if cloud != next{cloud=next}
    }
    func refreshReplica(_ copy:VaultReplica,manual:Bool){
        guard !sendingCiphertext,let old=bytes,let worker=workerURL,let root=groups.first?.id,!mergeWriting,!edgeActive else{return}
        if manual{mergeDeferred=false;reloadFailed=false}
        guard networkAvailable else{offline("离线");return}
        guard !mergeDeferred,!reloadFailed else{return}
        let token=session,stamp=lastStamp,folder=backupDirectory
        checking=true
        Task{
            defer{
                if session==token{
                    checking=false
                    if syncRetry{syncRetry=false;refreshCloud()}
                }
            }
            @MainActor func live()->Bool{
                session==token && opened && replica==copy && !busy && !savingChanges && !mergeWriting &&
                !edgeActive && !quitWaiting && bytes==old && networkAvailable
            }
            let state=await Task.detached(priority:.utility){copy.status(stamp)}.value
            guard live() else{return}
            if state.conflict{
                replicaVerified=false;replicaConflict=false;cloud=state.text
                if mayAdopt {handleCloudConflict(state.versions)}
                return
            }
            guard state.available else{offline(state.text);return}
            if !manual,replicaVerified,!replicaPending,!state.changed,!stale,stamp != nil,
               ProcessInfo.processInfo.systemUptime-lastVerified<60{
                if cloud != state.text{cloud=state.text}
                return
            }
            do{
                let (image,remote,when)=try await Task.detached(priority:.utility){()->(VaultReplica.Snapshot,Data,Date?) in
                    guard let image=try copy.read(),image.current==old else{throw Failure.conflict}
                    let when=try? copy.file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
                    let remote=try Store.read(copy.file)
                    return (image,remote,when)
                }.value
                guard live() else{return}
                let action=image.action(remote:remote)
                if action != .equal{replicaVerified=false}
                if action != .equal && !mayAdopt && action != .push{
                    cloud="云端有更新 · 操作后核对"
                    return
                }
                switch action{
                case .equal:
                    if image.pending != nil{
                        try await Task.detached{try copy.acknowledge(remote,from:image)}.value
                        guard live() else{return}
                    }
                    let first = !replicaVerified
                    replicaPending=false;replicaVerified=true;replicaConflict=false
                    stale=false;hasCloudConflict=false;seenVersions=[];lastStamp=when
                    lastVerified=ProcessInfo.processInfo.systemUptime;cloud=state.text
                    if first{syncShortcuts(rows,file:copy.file)}
                    if manual{message("本机副本与 iCloud Drive 文件一致")}
                case .push:
                    cloud="已保存到本机 · 正在同步"
                    // Compare the previous encrypted bytes while holding the
                    // coordinated write. Never recreate a missing remote file.
                    try await Task.detached(priority:.utility){
                        try copy.publish(image,backups:folder)
                    }.value
                    guard live() else{return}
                    replicaPending=false;lastStamp=nil;cloud="已写入 iCloud Drive · 检查上传"
                    syncRetry=true
                case .pull:
                    cloud="正在核对云端更新"
                    let pw=password
                    let result=try await Task.detached(priority:.utility){
                        let decoded=try Store.run(Request(op:"open",password:pw,blob:remote),worker:worker)
                        guard decoded.groups.first?.id==root else{throw Failure.unrelated}
                        guard try Store.read(copy.file)==remote else{throw Failure.conflict}
                        return decoded
                    }.value
                    guard live(),mayAdopt else{return}
                    // Only the short, atomic local install is exclusive. The
                    // cloud read and decryption above never gate local editing.
                    busy=true;progress="正在应用已核对的更新…"
                    defer{if token==session{busy=false}}
                    try await Task.detached{try copy.seed(remote,replacing:image)}.value
                    guard session==token,opened,replica==copy,bytes==old else{return}
                    engine?.close();engine=nil;bytes=remote;format=result.version
                    groups=result.groups;rows=Self.sortedRows(result.rows)
                    if !rows.contains(where:{$0.id==chosen}){chosen=""}
                    if scope.hasPrefix("#") && !tags.contains(String(scope.dropFirst())){filter("all")}
                    undoTargets=[:];originalFolders=[:];lastStamp=nil
                    stale=false;replicaPending=false;replicaConflict=false;hasCloudConflict=false
                    cloud="已应用云端更新";syncRetry=true
                case .merge:
                    cloud="正在合并本机与云端修改"
                    let pw=password
                    let plan=try await Task.detached(priority:.utility){()->MergePlan in
                        let result=try Store.run(Request(op:"mergePreview",password:pw,blob:remote,other:old,basis:image.base),worker:worker)
                        guard let plan=result.plan else{throw Failure.verify}
                        return plan
                    }.value
                    guard live(),mayAdopt else{return}
                    let input=MergeInput(file:copy.file,source:copy.pending,primary:remote,other:old,version:nil,
                                         plan:plan,automatic:true,replicaSnapshot:image)
                    busy=true;replicaConflict=true;stale=true;problem=""
                    if plan.conflicts.isEmpty{beginWrite(input,choices:[:])}
                    else{cloud="本机与云端有冲突";mergeInput=input}
                }
            }catch{
                guard session==token,opened,bytes==old,!savingChanges else{return}
                let reason=error as? Failure
                if reason == .bad || reason == .unrelated || reason == .invalid || reason == .verify {
                    reloadFailed=true;stale=true;offline("版本无法验证")
                    problem="云端密码、文件或库身份已变化，未覆盖任一版本。请核对后重试。"
                }else if reason == .referenced || reason == .vaultSize{
                    reloadFailed=true;stale=true;offline("合并已暂停")
                    problem=reason?.rawValue ?? Failure.conflict.rawValue
                }else{offline("等待重新核对")}
            }
        }
    }
}

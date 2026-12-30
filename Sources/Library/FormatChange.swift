import AppKit

extension Library {
    var formatBlock:String? {
        if !replicaReady{return syncRestriction}
        if stale || hasCloudConflict{return "请先检查同步，处理云端更新或冲突。"}
        if recoveryURL != nil || !failedEdits.isEmpty || pendingItems.contains(where:{$0.kind=="edits"}){
            return "请先在「本机恢复」处理尚未保存的更改。"
        }
        if !packageReady || pendingWrites>0 || formatWrite != nil || reviewPanel != nil {
            return "请等待编辑、保存和授权操作结束。"
        }
        return nil
    }

    // Authorize the exact bytes shown when the user requested confirmation.
    // The worker does not receive paths and cannot commit the result itself.
    func changeFormat(_ archive:VaultBackups,expected:Data,rollback:BackupItem?,master:String?)async throws->MigrationReport {
        let token=session
        func valid()->Bool{
            opened && managingBackups && session==token && file==archive.file && backupDirectory==archive.root &&
            bytes==expected && formatBlock==nil && (rollback==nil ? ["3.1","4.0"].contains(format):format=="4.1")
        }
        guard valid(),let worker=workerURL,let root=groups.first?.id else{throw Failure.conflict}
        let action=rollback==nil ? "升级到 KDBX 4.1":"回滚至升级前的原件"
        if let master {
            try verifyOpenMaster(master)
        }else{
            guard await approveAction("Cove · "+action) else{throw MigrationIssue.locked}
        }
        guard valid() else{throw Failure.conflict}
        let pw=password
        busy=true;mergeWriting=true
        progress=rollback==nil ? "正在转换并重新解锁副本…":"正在核对原件和当前密码库…"
        defer{
            formatWrite=nil;mergeWriting=false
            if token==session {
                busy=false
                if stale {refreshCloud(manual:true)}
            }
            if quitWaiting {quitWaiting=false;NSApp.terminate(nil)}
        }
        do{
            let plan=try await Task.detached(priority:.userInitiated){
                try FormatMigration.prepare(archive:archive,source:expected,rollback:rollback,password:pw,worker:worker)
            }.value
            guard session==token,opened,managingBackups,file==archive.file,bytes==expected,
                  !stale,!hasCloudConflict else{throw MigrationIssue.locked}
            let result=plan.result
            guard result.groups.first?.id==root,let report=result.migration,
                  result.rows.count==rows.count,result.groups.count==groups.count else{throw Failure.verify}
            progress="正在保存原件并复核磁盘文件…"
            let copy=replica
            let write=Task.detached(priority:.userInitiated){
                try plan.commit()
                if let copy,let data=result.blob{
                    try copy.seed(data,replacing:VaultReplica.Snapshot(base:expected,pending:nil))
                }
            }
            formatWrite=write
            try await write.value
            guard session==token,opened else{throw MigrationIssue.locked}
            engine?.close();engine=nil
            bytes=result.blob;format=result.version;rows=Self.sortedRows(result.rows);groups=result.groups
            replicaVerified=false;lastStamp=nil;reloadFailed=false;stale=true;cloud="正在检查同步"
            didSave()
            return report
        }catch{
            if session==token && (error as? Failure == .conflict || error as? MigrationIssue == .readback || error as? MigrationIssue == .cloud){
                stale=true
            }
            throw error
        }
    }
}

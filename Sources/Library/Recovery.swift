import AppKit

extension Library {
    func rebuildLocal(master:String="")async{
        guard local==nil,canMerge,!stale,let file,let root=groups.first?.id,let worker=workerURL else{return}
        let token=session
        // A damaged local.kdbx also makes the PIN record inaccessible.
        // Recheck the master solely for archiving this broken workspace.
        if recoveryWithMaster{
            do{try verifyPINMaster(master)}
            catch{if session==token{localWarning="主密码不正确，未封存旧目录。"};return}
        }else{
            guard await approveAction("封存旧的本机恢复目录并创建新的本机恢复库") else{return}
        }
        guard token==session,canMerge,!stale,local==nil,self.file==file else{return}
        let pw=password
        busy=true;progress="正在封存旧的本机目录…"
        let disk=await Task.detached{try? LocalStore.startFresh(file:file,rootID:root,password:pw,worker:worker)}.value
        guard session==token && opened else{return}
        busy=false
        if let disk{readLocalState(disk);message("旧目录已保留，本机恢复库已重建。")}
        else{localWarning="重建失败，请检查本机存储空间和目录权限。"}
    }
    var legacyRecoveryCount:Int{
        let folder=backupDirectory.appendingPathComponent("Recovery")
        let files=(try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? []
        return files.filter{$0.hasPrefix("Cove-recovery-") && $0.hasSuffix(".kdbx")}.count
    }
    func readLocalState(_ disk:LocalStore){
        local=disk;localWarning=""
        loadPIN(disk)
        do{
            if FileManager.default.fileExists(atPath:disk.url("activity.sealed").path){
                activity=try disk.read("activity.sealed",as:LocalActivity.self)
            }else{activity=LocalActivity();storeActivity()}
            if !rememberRecent && !activity.recent.isEmpty{activity.recent=[];storeActivity()}
        }catch{activity=LocalActivity();localWarning="本机使用记录无法读取，原件已保留。";activityBlocked=true}
        discoverPending()
    }
    func discoverPending(){
        guard let local else{return}
        do{pendingItems=try local.pending().filter{$0.id != saveRun?.logID && $0.id != draftID}}
        catch{localWarning="无法检查本机恢复记录。"}
    }
    func storeActivity(){
        guard let local,!activityBlocked else{return}
        do{try local.seal(activity,"activity.sealed")}
        catch{localWarning="无法更新本机使用记录，请检查磁盘空间。"}
    }
    func didSave(){activity.saved=Date();storeActivity()}
    func stageDraft(_ snapshot:EditorSnapshot){
        guard opened,draft != nil else{return}
        guard let local else{draftWarning=true;return}
        let key=draftID ?? UUID()
        do{
            try local.seal(snapshot,key.uuidString+".draft.sealed")
            draftID=key;draftWarning=false
        }catch{draftWarning=true}
    }
    func finishDraft(){
        resetCreation()
        if let draftID{
            do{try local?.retire(draftID,kind:"draft")}
            catch{localWarning="草稿清理未完成，请查看本机恢复记录。"}
        }
        draftID=nil;draftWarning=false;resuming=nil
    }
    func resume(_ item:PendingItem)async{
        guard let local,canMerge,!stale else{return}
        let token=session
        if item.kind=="draft"{
            do{
                var saved=try local.read(item.id.uuidString+".draft.sealed",as:EditorSnapshot.self)
                if saved.row.protectedNote || saved.row.guarded==true || activeRow(saved.row.id)?.guarded==true{
                    guard await approveAction("恢复受保护的草稿"),opened,session==token,canMerge else{return}
                }
                if !saved.row.id.isEmpty,activeRow(saved.row.id)?.changed != saved.row.changed {
                    guard !saved.row.isFile else{problem="文件包已变化，请先核对现有版本。";return}
                    saved.row.id="";saved.row.title+=" · 恢复草稿"
                }
                if groupNames[saved.row.group]==nil{saved.row.group=groups.first?.id ?? ""}
                resuming=saved;draftID=item.id;pendingItems.removeAll{$0.id==item.id};draft=saved.row
            }catch{problem="草稿校验失败，已保留原件。"}
        }else if let worker=workerURL{
            let pw=password
            busy=true;progress="正在从加密日志生成独立恢复副本…"
            let copy=await Task.detached{try? local.materialize(item.id,password:pw,worker:worker)}.value
            guard token==session,opened else{return}
            busy=false
            guard let copy else{problem="恢复日志校验或重建失败，原件和主库保持不变。";return}
            previewMerge(copy)
        }
    }
    func removePending(_ item:PendingItem){
        guard canMerge,pendingItems.contains(where:{$0.id==item.id}) else{return}
        do{try local?.retire(item.id,kind:item.kind);discoverPending()}
        catch{problem="未能清理本机记录。"}
    }
    func clearWorkspace(){
        local=nil;agentUntil=[:];recoveryLogID=nil;activity=LocalActivity();activityBlocked=false
        pendingItems=[];localWarning="";draftWarning=false;draftID=nil;resuming=nil
        recoveryURL=nil;pendingWrites=0;showWorkspace=false
        clearNavigation()
    }
}

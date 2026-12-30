import AppKit
import CryptoKit

// The running batch and the next batch are serialized against one file revision.
@MainActor final class SaveRun {
    var inFlight=0
    var recovering=false,recoveryOnly=false
    var queued=[Mutation]()
    var callbacks=[(Bool)->Void]()
    var committedGroups:[Folder]
    var committed:[Row]
    var previous:Data
    let file:URL,worker:URL,backups:URL
    let password:String,token:UUID
    let logID=UUID()
    let replica:VaultReplica?
    let disk:LocalStore?
    private var basis:Data?
    private var sent=[Mutation]()
    var runtime:VaultSession?
    func stage(_ changes:[Mutation])throws{
        let all=sent+changes
        if let disk{
            if all.isEmpty{try disk.retire(logID,kind:"edits");basis=nil}
            else{
                let hash=basis ?? Data(SHA256.hash(data:previous))
                try disk.record(logID,basis:hash,operations:all,original:basis==nil ? previous:nil)
                basis=hash
            }
        }
        #if !TESTING
        guard disk != nil else{throw Failure.disk}
        #endif
        queued=changes
    }
    func takeBatch()->[Mutation]{
        let batch=queued;sent+=batch;queued.removeAll();return batch
    }
    init(_ m:Library,file:URL,worker:URL,previous:Data){
        replica=m.replica;disk=m.local;self.file=file;self.worker=worker;self.previous=previous
        committed=m.rows;committedGroups=m.groups;runtime=m.engine;password=m.password;token=m.session;backups=m.backupDirectory
    }
}
extension Library {
    var savingChanges:Bool {saveRun != nil || browserWrite != nil}
    func stageChanges(_ run:SaveRun,_ changes:[Mutation])->Bool{
        do{try run.stage(changes);return true}
        catch{problem="无法写入本机加密日志，本次操作未提交。请检查磁盘空间和本机恢复库。";return false}
    }

    func startQueue(_ run:SaveRun){
        pendingWrites=run.queued.count+run.inFlight
        guard saveRun==nil else{return}
        saveRun=run;cloud="等待本机保存"
        Task { [self] in
            try? await Task.sleep(nanoseconds:200_000_000)
            await drain(run)
        }
    }
    func submit(_ op:String,row:Row?,name:String?,complete:((Bool)->Void)?,keepEditor:Bool=false){
        func reject(_ text:String){problem=text;complete?(false)}
        if row?.isolated==true{return reject("文件包已隔离，请先从备份恢复。")}
        let recoverDraft=hasCloudConflict && op=="edit" && draft != nil && row?.id==draft?.id
        guard opened,!busy,!quitWaiting,(!stale || recoverDraft || (keepEditor && row?.isNote==true)),let file,let bytes,let worker=workerURL else{return reject(Failure.conflict.rawValue)}
        guard saveRun?.recovering != true else{return reject("正在保留恢复副本，请稍后重试。")}
        guard !edgeActive || complete != nil else{return reject("请先完成当前授权。")}
        let run=saveRun ?? SaveRun(self,file:file,worker:worker,previous:bytes)
        if stale {run.recoveryOnly=true}
        let fresh=UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        if op=="group",let name,!name.isEmpty,let root=groups.first {
            let parent=groups.first{$0.id==scope} ?? root
            let path=parent.id==root.id ? name:parent.name+" / "+name
            guard !groups.contains(where:{$0.name==path}) else{return reject("此分组名称已存在。")}
            guard stageChanges(run,run.queued+[Mutation(op:op,newID:fresh,parent:parent.id,name:name)]) else{complete?(false);return}
            groups.append(Folder(id:fresh,name:path));addingGroup=false;filter(fresh)
        }else if var entry=row {
            let isNew=entry.id.isEmpty
            let current=rows.first{$0.id==entry.id}
            guard isNew ? op=="edit":current != nil else{return reject("条目已变化，请重新选择。")}
            if op=="star",let current {
                entry=current;entry.star.toggle()
                entry.tags.removeAll{$0=="Favorite"}
                if entry.star {entry.tags.append("Favorite")}
            }else if op=="edit" {
                guard groups.contains(where:{$0.id==entry.group}),!entry.title.isEmpty,!entry.bin else{return reject("请检查分组和标题。")}
                if entry.isKube{
                    guard let k=entry.kube,entry.secret.isEmpty,!rows.contains(where:{
                        !$0.bin && $0.id != entry.id && ($0.kube?.context==k.context || (k.preferred && $0.kube?.preferred==true))
                    }) else{return reject("上下文名称重复、已存在默认项或配置无效。")}
                }
                if entry.kind=="SSH 密钥"{
                    guard let line=entry.publicIdentity else{return reject("请导入或生成匹配的 SSH 密钥对。")}
                    entry.sshPublicKey=line
                }else{entry.sshPublicKey=nil}
                if let current,current.kind=="SSH 密钥",!usingSSHKey(current.id).isEmpty,
                   current.sshInfo?.publicLine != entry.sshInfo?.publicLine || entry.kind != current.kind {
                    return reject("该密钥已关联服务器。请新建密钥，再逐台切换关联。")
                }
                if let id=entry.server?.keyID,!id.isEmpty{
                    guard entry.isServer,entry.server?.terminal==true,entry.secret.isEmpty,
                          rows.contains(where:{$0.id==id && !$0.bin && !$0.expired && $0.sshInfo != nil})
                    else{return reject("请重新选择可用的 SSH 密钥。")}
                }
                if entry.kind=="API Key",let config=entry.credential {
                    if let issue=config.issue(entry,forRun:false){return reject(issue)}
                    if config.cloud,let old=current,old.api.provider==config.provider {
                        let changedID=old.api.identifier != config.identifier
                        let changedSecret=old.secret != entry.secret
                        if changedID != changedSecret{return reject("轮换时请同时更新 ID 和密钥，避免新旧凭据混用。")}
                        if changedID && !config.token.isEmpty && config.token==old.api.token{return reject("请同时更新临时令牌或清空令牌。")}
                    }
                }
                if let domains=entry.loginDomains,entry.kind != "登录" || !domains.valid{return reject("请检查泛域名和排除名单。")}
                if let rule=entry.tool,let issue=rule.issue(entry,others:rows){return reject(issue)}
                let secret=entry.secret.lowercased()
                entry.ref=secret.hasPrefix("{ref:p@i:") && secret.hasSuffix("}") ? String(secret.dropFirst(9).dropLast()):""
                if let current {
                    entry.star=current.star;entry.history=current.history+1
                }
                entry.tags.removeAll{$0=="Favorite"}
                if entry.star {entry.tags.append("Favorite")}
            }else if op=="restore" {
                entry.bin=false;entry.group=groups.first?.id ?? ""
            }else{return reject("无效操作")}
            entry.changed=ISO8601DateFormatter.fractional.string(from:Date())
            guard stageChanges(run,run.queued+[Mutation(op:op,row:entry,newID:isNew ? fresh:nil)]) else{complete?(false);return}
            if op=="edit",draft != nil{finishDraft()}
            if isNew {entry.id=fresh}
            var updated=rows
            if let i=updated.firstIndex(where:{$0.id==entry.id}){updated[i]=entry}else{updated.append(entry)}
            rows=Self.sortedRows(updated)
            if op=="edit" || op=="restore" {
                if !matches(entry) || !query.isEmpty {filter("all")}
                if scope=="server",let server=entry.server{collapsed.remove(byMachine ? server.machine:server.environment)}
                if !keepEditor {draft=nil}
            }
            chosen=entry.id
        }else{return reject("条目或分组无效。")}
        problem="";toast=""
        if let complete {run.callbacks.append(complete)}
        startQueue(run)
    }
    private func drain(_ run:SaveRun)async {
        let activity=ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.suddenTerminationDisabled],reason:"保存 Cove 密码库")
        defer{ProcessInfo.processInfo.endActivity(activity)}
        var failure:Failure?
        var batch=[Mutation](),callbacks=[(Bool)->Void]()
        do{
            while !run.queued.isEmpty {
                batch=run.takeBatch();run.inFlight=batch.count
                callbacks=run.callbacks;run.callbacks.removeAll()
                if run.recoveryOnly {throw Failure.conflict}
                let previous=run.previous,file=run.file,backups=run.backups,copy=run.replica
                let req=Request(op:"queue",password:run.password,blob:previous,changes:batch)
                let runtime:VaultSession
                if let existing=run.runtime{runtime=existing}
                else {runtime=try VaultSession(run.worker);run.runtime=runtime}
                let (saved,result,stamp)=try await Task.detached(priority:.userInitiated){()->(Data,Response,Date?) in
                    let result=try runtime.request(req)
                    guard let saved=result.blob else {throw Failure.verify}
                    try Store.saveWorking(saved,at:file,previous:previous,backupDir:backups,replica:copy)
                    let stamp=copy != nil ? nil:try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
                    return (saved,result,stamp)
                }.value
                run.previous=saved;run.inFlight=0
                if copy==nil{syncShortcuts(result.rows,file:file)}
                if let copy,run.token != session,!opened,self.file==file{
                    encryptedUpload=EncryptedUpload(copy,saved);retryUploadAfter=0
                }
                if run.token==session {
                    pendingWrites=run.queued.count;didSave();bytes=saved;lastStamp=stamp;markReplicaSaved()
                    run.committed=Self.sortedRows(result.rows);run.committedGroups=result.groups
                    if run.queued.isEmpty {
                        rows=run.committed;groups=result.groups
                    }
                }
                callbacks.forEach{$0(true)};callbacks=[];batch=[]
            }
        }catch{failure=error as? Failure ?? .disk}
        if failure != nil || run.token != session {run.runtime?.close();engine=nil}
        else {engine=run.runtime}
        if let error=failure {
            run.recovering=true
            let unsaved=batch+run.queued
            callbacks+=run.callbacks
            undoTargets=[:]
            if run.token==session {
                rows=run.committed;groups=run.committedGroups;marked=[];selecting=false
                if !["all","bin","link","star","api","ssh","kube","server","notes","files","web"].contains(scope) && !groups.contains(where:{$0.id==scope}){filter("all")}
                if error == .conflict || error == .disk {stale=true}
            }
            problem="更改未全部保存。"+error.rawValue
            cloud="请检查保存状态"
            let edits=unsaved.filter{$0.op=="edit"}
            if !edits.isEmpty {
                // Preserve pending input as a separate verified KDBX, never overwrite a conflicting main file.
                let worker=run.worker,folder=run.backups.appendingPathComponent("Recovery")
                let recovery=Request(op:"queue",password:run.password,blob:run.previous,changes:unsaved)
                let restored=await Task.detached{()->URL? in
                    do{
                        guard let blob=try Store.run(recovery,worker:worker).blob else{return nil}
                        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                        let url=folder.appendingPathComponent("Cove-recovery-"+UUID().uuidString+".kdbx")
                        try blob.write(to:url,options:.withoutOverwriting)
                        guard try Data(contentsOf:url)==blob else{return nil}
                        return url
                    }catch{return nil}
                }.value
                if let restored {
                    if run.token==session{recoveryURL=restored;recoveryLogID=run.logID}
                    problem="主库未写入。已另存加密恢复副本，请核对后再合并。"
                }else if run.token==session {
                    failedEdits+=edits.compactMap{$0.row}
                    problem="无法写入。请在锁定前取回未保存内容。"
                }else{problem="未能保存更改或建立恢复副本，请检查磁盘。"}
            }
            callbacks.forEach{$0(false)}
        }
        if failure==nil{
            do{try run.disk?.retire(run.logID,kind:"edits")}
            catch{if run.token==session{localWarning="主库已保存，本机日志待清理。"}}
        }
        saveRun=nil;pendingWrites=0
        if run.token==session{discoverPending()}
        if failure==nil && run.token==session {
            cloud=replicaPending ? "本机已保存 · 待同步":"正在检查同步"
            refreshCloud()
        }
        if quitWaiting {
            quitWaiting=false
            if failure != nil {NSApp.activate(ignoringOtherApps:true)}
            if failure == nil {NSApp.terminate(nil)}
        }
    }
}
extension ISO8601DateFormatter {
    static let fractional:ISO8601DateFormatter={let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime,.withFractionalSeconds];return f}()
}

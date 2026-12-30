import SwiftUI
import UniformTypeIdentifiers

struct CloudVersion:@unchecked Sendable {
    let key:NSObject
    let version:NSFileVersion?
    let url:URL
    init?(_ v:NSFileVersion){
        guard !v.isResolved,let identifier=v.persistentIdentifier as? NSObject else{return nil}
        key=identifier;version=v;url=v.url
    }
    #if TESTING
    init(simulated url:URL){self.url=url;key=url as NSURL;version=nil}
    #endif
}
struct MergeConflict:Decodable,Identifiable {
    let id,title,left,right,reason:String
}
struct MergePlan:Decodable {
    let conflicts:[MergeConflict]
    let added,updated,retained,folders:Int
}
struct MergeInput:Identifiable,@unchecked Sendable {
    let id=UUID()
    let file,source:URL
    let primary,other:Data
    let version:NSFileVersion?
    let plan:MergePlan
    var automatic=false
    var replicaSnapshot:VaultReplica.Snapshot?=nil
    var title:String {
        guard let version else{return source.lastPathComponent}
        return "iCloud 冲突副本 · "+(version.modificationDate?.formatted() ?? "时间未知")
    }
    static func prepare(file:URL,source:URL?,password:String,worker:URL,candidate:CloudVersion?=nil)throws->MergeInput {
        let versions=NSFileVersion.unresolvedConflictVersionsOfItem(at:file) ?? []
        let version=candidate?.version ?? (source==nil ? versions.first:nil)
        if let candidate,candidate.version != nil {
            guard versions.compactMap(CloudVersion.init).contains(where:{$0.key==candidate.key}) else{throw Failure.conflict}
        }
        guard let url=source ?? candidate?.url ?? version?.url,url.standardizedFileURL != file.standardizedFileURL else{throw Failure.noCopy}
        if source != nil && !versions.isEmpty {throw Failure.mergeCloud}
        let main=try Store.read(file,allowConflict:version != nil)
        let other=try Store.read(url,allowConflict:version != nil)
        let result=try Store.run(Request(op:"mergePreview",password:password,blob:main,other:other),worker:worker)
        guard let plan=result.plan else{throw Failure.verify}
        return MergeInput(file:file,source:url,primary:main,other:other,version:version,plan:plan,automatic:candidate != nil)
    }
    func commit(_ merged:Data,backups:URL)throws {
        guard merged.count<=64*1024*1024 else{throw Failure.disk}
        var err:NSError?,result:Result<Void,Error>?
        let coordinator=NSFileCoordinator()
        coordinator.coordinate(readingItemAt:source,options:[],writingItemAt:file,options:.forReplacing,error:&err){src,dst in
            result=Result {
                try Store.trusted(dst,allowConflict:version != nil)
                try Store.trusted(src,allowConflict:version != nil)
                guard try Data(contentsOf:dst)==primary,try Data(contentsOf:src)==other else{throw Failure.conflict}
                if let version {
                    let conflicts=NSFileVersion.unresolvedConflictVersionsOfItem(at:dst) ?? []
                    guard conflicts.contains(where:{$0.url==version.url && ($0.persistentIdentifier as? NSObject)?.isEqual(version.persistentIdentifier)==true}) else{throw Failure.conflict}
                }
                let dir=backups.appendingPathComponent("Merge/"+id.uuidString)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                for (name,data) in [("Main.kdbx",primary),("Other.kdbx",other)]{
                    let path=dir.appendingPathComponent(name)
                    try data.write(to:path,options:.withoutOverwriting)
                    guard try Data(contentsOf:path)==data else{throw Failure.verify}
                }
                guard try Data(contentsOf:dst)==primary,try Data(contentsOf:src)==other else{throw Failure.conflict}
                try merged.write(to:dst,options:.atomic)
                guard try Data(contentsOf:dst)==merged else{throw Failure.verify}
                if let version,!version.isResolved {version.isResolved=true}
            }
        }
        guard let result else{throw Failure.disk}
        try result.get()
    }
}

extension Library {
    var canMerge:Bool {opened && !busy && !savingChanges && !edgeActive && !quitWaiting && !selecting && draft==nil && !addingGroup && mergeInput==nil && !mergeWriting}
    func pickMerge(in folder:URL?=nil){
        guard canMerge else{return}
        let panel=NSOpenPanel()
        if let folder,FileManager.default.fileExists(atPath:folder.path){panel.directoryURL=folder}
        panel.allowedContentTypes=[UTType(filenameExtension:"kdbx") ?? .data]
        panel.prompt="预览合并";panel.message="选择同一密码库的另一份 KDBX。预览不会修改文件。"
        if panel.runModal() == .OK,let source=panel.url{previewMerge(source)}
    }
    func handleCloudConflict(_ versions:[CloudVersion]){
        guard opened else{return}
        if !stale{stale=true}
        if !hasCloudConflict{hasCloudConflict=true}
        guard canMerge,pendingNote==nil,NSApp?.modalWindow==nil,NSApp?.mainWindow?.attachedSheet==nil,
              let next=versions.first(where:{!seenVersions.contains($0.key)}) else{return}
        seenVersions.insert(next.key)
        previewMerge(candidate:next)
    }
    func previewMerge(_ source:URL?=nil,candidate:CloudVersion?=nil){
        guard canMerge,let file,let worker=workerURL else{return}
        if replicaConflict{refreshCloud(manual:true);return}
        if source != nil && !replicaReady{message(syncRestriction);return}
        let token=session,pw=password
        busy=true;problem="";progress="正在对比两个加密版本…"
        Task {
            do {
                let input=try await Task.detached(priority:.userInitiated){
                    try MergeInput.prepare(file:file,source:source,password:pw,worker:worker,candidate:candidate)
                }.value
                guard session==token,opened else{return}
                if bytes != input.primary || input.version != nil {stale=true}
                if let id=input.version?.persistentIdentifier as? NSObject {seenVersions.insert(id)}
                if input.automatic && input.plan.conflicts.isEmpty {
                    beginWrite(input,choices:[:])
                }else{mergeInput=input}
            }catch{
                guard session==token else{return}
                problem=(error as? Failure ?? .disk).rawValue;busy=false
            }
        }
    }
    func cancelMerge(){
        if mergeInput?.replicaSnapshot != nil{mergeDeferred=true;cloud="等待处理本机与云端冲突"}
        mergeInput=nil;busy=false
    }
    func applyMerge(_ input:MergeInput,choices:[String:String]){
        guard opened,mergeInput?.id==input.id,input.plan.conflicts.allSatisfy({["local","remote"].contains(choices[$0.id] ?? "")}) else{return}
        beginWrite(input,choices:choices)
    }
    func beginWrite(_ input:MergeInput,choices:[String:String]){
        guard opened,input.file==file,let worker=workerURL,!mergeWriting else{return}
        let token=session,folder=backupDirectory,copy=replica
        let req=Request(op:"mergeApply",password:password,blob:input.primary,other:input.other,choices:choices,basis:input.replicaSnapshot?.base)
        mergeInput=nil;progress="正在加密、复核并备份两个版本…";mergeWriting=true
        Task {
            defer{
                mergeWriting=false
                if copy != nil,token==session,!quitWaiting,!mergeDeferred{refreshCloud()}
                if quitWaiting {quitWaiting=false;if problem.isEmpty {NSApp.terminate(nil)}}
            }
            do {
                let result=try await Task.detached(priority:.userInitiated){try Store.run(req,worker:worker)}.value
                guard session==token,opened,let merged=result.blob else{return}
                let remaining=try await Task.detached(priority:.userInitiated){()->Bool in
                    if let snapshot=input.replicaSnapshot{
                        guard try copy?.read()==snapshot else{throw Failure.conflict}
                    }
                    try input.commit(merged,backups:folder)
                    if let copy{
                        if let snapshot=input.replicaSnapshot{try copy.acknowledge(merged,from:snapshot)}
                        else if let snapshot=try copy.read(),snapshot.pending==nil{try copy.seed(merged,replacing:snapshot)}
                        return copy.hasPending
                    }
                    return false
                }.value
                guard session==token,opened else{return}
                replicaVerified=false;replicaPending=remaining;replicaConflict=false;mergeDeferred=false
                if remaining{
                    // Resolve native NSFileVersion conflicts first. The pending
                    // local branch is still the visible version until reconciled.
                    busy=false;stale=false;hasCloudConflict=false;lastStamp=nil;return
                }
                engine?.close();engine=nil;bytes=merged;format=result.version;rows=Self.sortedRows(result.rows);groups=result.groups
                syncShortcuts(result.rows,file:input.file)
                undoTargets=[:];originalFolders=[:]
                if !input.automatic {filter("all")}
                didSave()
                if let local{
                    for item in pendingItems where item.kind=="edits" &&
                        (local.url(item.id.uuidString+".kdbx")==input.source || (input.source==recoveryURL && item.id==recoveryLogID)){
                        try? local.retire(item.id,kind:"edits")
                        if recoveryLogID==item.id{recoveryURL=nil;recoveryLogID=nil}
                    }
                    discoverPending()
                }
                if input.source==recoveryURL {recoveryURL=nil}
                lastStamp=nil;busy=false;stale=true;reloadFailed=false
                message(input.automatic && choices.isEmpty ? "已自动合并 iCloud 版本 · 两份原件已备份":"合并完成 · 两份原件已备份")
                if copy==nil{refreshCloud()}
            }catch{
                guard session==token else{return}
                problem=(error as? Failure ?? .disk).rawValue;busy=false;stale=true
                if input.replicaSnapshot != nil{mergeDeferred=true;cloud="合并未完成 · 本机修改已保留"}
            }
        }
    }
}

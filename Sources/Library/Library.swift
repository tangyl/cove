import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import LocalAuthentication
import Network

enum CoveDefaults {
    static let lockOptions=[1,3,5,10,15]
    static let clipOptions=[10,20,30,60]
    static var idleMinutes:Int{
        let n=UserDefaults.standard.integer(forKey:"idleMinutes")
        return lockOptions.contains(n) ? n:5
    }
    static var clipboardSeconds:Int{
        let n=UserDefaults.standard.integer(forKey:"clipboardSeconds")
        return clipOptions.contains(n) ? n:20
    }
    static var promptOnLaunch:Bool{UserDefaults.standard.object(forKey:"promptOnLaunch") as? Bool ?? true}
}
@MainActor final class Library:ObservableObject {
    @Published var file:URL? {didSet{if oldValue != file{encryptedUpload=nil;pinSession=nil;pinBlocked=false;resetCreation();clearApprovalSession();clearWorkspace()};updateTouch()}}
    @Published var domainSuggestion:String?
    @Published var touchEnabled=false
    @Published var lid=MacLid.unknown
    var sensorless:Bool?
    var authRevision=UUID()
    #if TESTING
    var testNoSensor=false
    var testLid=MacLid.unknown
    #endif
    @Published var pinSession:PINSession?
    @Published var pinBlocked=false
    var masterChecksRemaining=PINPolicy.attempts
    weak var settingsWindow:NSWindow?
    weak var statusItem:NSStatusItem?
    var hasStatusMenu:Bool{statusItem?.isVisible==true && statusItem?.button != nil}
    var pendingWindowUnlock=false
    @Published var past=[NavigationPoint]()
    @Published var future=[NavigationPoint]()
    var listOffset:CGFloat=0,restoreOffset:CGFloat=0
    @Published var scrollRevision=0
    var local:LocalStore?
    var activityBlocked=false
    @Published var creation:EntryRequest?
    var creationFile:URL?
    var creationSource=""
    var showMainForEntry:(()->Void)?
    var draftID:UUID?
    var resuming:EditorSnapshot?
    @Published var activity=LocalActivity(){didSet{if scope=="recent" && oldValue.recent != activity.recent{listCache.resetFilter()}
        if oldValue.issued != activity.issued || oldValue.since != activity.since{
            listCache.summary=nil
            if scope=="due"{listCache.resetFilter()}
        }}}
    @Published var showWorkspace=false
    @Published var pendingItems=[PendingItem]()
    @Published var draftWarning=false
    @Published var localWarning=""
    @Published var pendingWrites=0
    var pendingNote:Row?
    @Published var approvals=ApprovalBook()
    var formatWrite:Task<Void,Error>?
    @Published var managingBackups=false
    var centerEditID:String?
    @Published var managingApprovals=false
    @Published var approvalError=""
    @Published var loadingApprovals=false
    var approvalDisk:ApprovalDisk?
    var pendingRevocation:ApprovalBook?
    var approvalWaiters=[CheckedContinuation<Void,Never>]()
    var approvalsLoaded=false
    @Published var shortcutErrors=[String:String]()
    @Published var mergeInput:MergeInput?
    @Published var mergeWriting=false
    var seenVersions=Set<NSObject>()
    @Published var hasCloudConflict=false
    @Published var byMachine = !UserDefaults.standard.bool(forKey:"groupServersByEnvironment"){
        didSet{
            if byMachine != oldValue {
                let active=chosen
                listCache.resetGroups();resetList();chosen=active
                UserDefaults.standard.set(!byMachine,forKey:"groupServersByEnvironment")
            }
        }
    }
    var vaultContext:LAContext?
    var touchStore=TouchStore()
    var popupChoices=[String:(origin:String,id:String,deadline:TimeInterval)]()
    @Published var lookingUp=false
    var lookupTask:Task<Void,Never>?
    @Published var duplicatesOpen=false
    @Published var batchOpen=false
    @Published var hotkeyOK=false
    var quickOnUnlock=false
    @Published var agentUntil=[String:TimeInterval]()
    var dismissQuick:(()->Void)?
    var quickWindow:NSPanel?
    var bucketOrder=[String:Int](){didSet{listCache.resetGroups()}}
    var rangeAnchor:String?
    var listCache=ListCache()
    @Published var rows=[Row](){didSet{popupChoices.removeAll();cancelLookup();listCache=ListCache()}}
    @Published var groups=[Folder](){didSet{cancelLookup();listCache=ListCache()}}
    @Published var format=""; @Published var opened=false; @Published var busy=false; @Published var creating=false
    @Published var locatedOrigin:String? {didSet{listCache.resetFilter()}}
    @Published var query="" {didSet {if query != oldValue {resetSearch()}}}
    @Published var scope="all" {didSet {if scope != oldValue {resetSearch()}}}
     @Published var chosen=""; @Published var draft:Row?; @Published var addingGroup=false
    @Published var problem=""; @Published var toast=""; @Published var focus=0; @Published var epoch=UUID(); @Published var stale=false
    @Published var cloud="正在检查"
    @Published var bridgeOnline=false
    @Published var selecting=false
    @Published var collapsed=Set<String>(){didSet{listCache.resetVisibility()}}
    @Published var marked=Set<String>()
    @Published var progress=""
    @Published var replica:VaultReplica?
    @Published var replicaPending=false
    @Published var replicaVerified=false
    @Published var replicaConflict=false
    @Published var unlockReport=""
    var encryptedUpload:EncryptedUpload?
    var sendingCiphertext=false,retryUploadAfter:TimeInterval=0
    var syncRetry=false,mergeDeferred=false
    var lastVerified:TimeInterval=0
    let network=NWPathMonitor()
    var networkAvailable=true
    var checking=false,reloadFailed=false,edgeActive=false
    var fillPanel:FillPanel?
    #if TESTING
    var testBrowserUnlock:((String)->String?)?
    var testBrowserInFront:(()->Bool)?
    #endif
    @Published var reviewPanel:ReviewPanel?
    var edgeDialog:NSAlert?,edgeContext:LAContext?
    var engine:VaultSession?
    var workerURL=Bundle.main.url(forResource:"vault",withExtension:"cjs")
    var backupDirectory=Store.backups
    @Published var saveRun:SaveRun?
    @Published var browserWrite:Task<Void,Error>?
    var recoveryLogID:UUID?
    @Published var recoveryURL:URL?
    @Published var failedEdits=[Row]()
    @Published var undoTargets=[String:String]()
    var originalFolders=[String:String]()
    var undoTag=UUID()
    @Published var quitWaiting=false
    var bytes:Data?,password="",pasteCount:Int?,session=UUID(),lastStamp:Date?
    private var messageID=UUID()
    private var last=ProcessInfo.processInfo.systemUptime
    private var started=false
    static var fallback:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Cove/Cove.kdbx")
    }
    init(){
        defer {updateTouch();refreshLid()}
        if let arg=CommandLine.arguments.dropFirst().first(where:{$0.hasPrefix("--suggest-domain=") || $0.hasPrefix("--suggest-ldap=")}){
            let pattern=String(arg.drop(while:{$0 != "="}).dropFirst()).lowercased()
            if LoginDomains.validPattern(pattern){domainSuggestion=pattern}
        }
        if let path=UserDefaults.standard.string(forKey:"last"){file=URL(fileURLWithPath:path)}
        else if FileManager.default.fileExists(atPath:Self.fallback.path){file=Self.fallback}
    }

    private func resetSearch(){
        cancelLookup()
        if locatedOrigin != nil{locatedOrigin=nil}
        listCache.resetFilter()
        resetList()
    }
    func choose(_ create:Bool){
        guard !opened,!busy,!edgeActive,!mergeWriting,!savingChanges else{return}
        pendingWindowUnlock=false
        quickOnUnlock=false
        let panel:NSSavePanel=create ? NSSavePanel():NSOpenPanel()
        panel.allowedContentTypes=[UTType(filenameExtension:"kdbx") ?? .data]
        panel.nameFieldStringValue="Cove.kdbx"
        panel.canCreateDirectories=true
        if panel.runModal() == .OK,let u=panel.url {
            if create && FileManager.default.fileExists(atPath:u.path){problem="请使用新的文件名，现有库不会被覆盖。";return}
            resetCreation();file=u;creating=create;problem="";epoch=UUID()
        }
    }
    func message(_ s:String){
        let key=UUID();messageID=key;toast=s
        DispatchQueue.main.asyncAfter(deadline:.now()+2.8){if self.messageID==key {self.toast=""}}
    }
    func copy(_ s:String,from id:String?=nil){
        guard opened,!s.isEmpty else{return}
        let p=NSPasteboard.general;p.clearContents()
        p.setData(Data(),forType:.init("org.nspasteboard.ConcealedType"))
        guard p.setString(s,forType:.string) else{return}
        if let used=id ?? selected?.id{
            let row=activeRow(used)
            let issued=row?.kind=="API Key" && row.map{entry in entry.api.items(entry).contains{!$0.visibleSetting && $0.value==s}}==true
            recordUse(used,issued:issued)
        }
        let count=p.changeCount;pasteCount=count
        let seconds=CoveDefaults.clipboardSeconds
        message("已复制 · "+String(seconds)+" 秒后清除")
        DispatchQueue.main.asyncAfter(deadline:.now()+Double(seconds)){if self.pasteCount==count{self.clearClipboard()}}
    }
    func clearClipboard(){
        let p=NSPasteboard.general
        if pasteCount==p.changeCount {p.clearContents()}
        pasteCount=nil
    }
    func mainWindowClosed(){
        quickOnUnlock=false
        pendingWindowUnlock=false
        // Closing the gate cannot invalidate a separate locked CLI operation.
        if !opened,reviewPanel?.waitsForCaller==true{return}
        idleLock()
    }
    func idleLock(){
        let restart=quickUnlockReady ? reviewPanel?.restartAfterIdleLock:nil
        lock()
        restart?(session)
    }
    func lock(){
        resetCreation()
        quickOnUnlock=false;dismissQuick?();duplicatesOpen=false;batchOpen=false;cancelLookup()
        formatWrite?.cancel()
        managingBackups=false
        clearApprovalSession()
        flushNote();clearWorkspace();pendingNote=nil;mergeInput=nil;shortcutErrors=[:];seenVersions=[];hasCloudConflict=false
        pendingWindowUnlock=false
        vaultContext?.invalidate();vaultContext=nil;updateTouch()
        browserWrite?.cancel()
        edgeContext?.invalidate();edgeContext=nil
        if let panel=fillPanel{panel.cancelOperation(nil);panel.orderOut(nil);fillPanel=nil}
        reviewPanel?.cancelOperation(nil);reviewPanel=nil
        if let alert=edgeDialog,NSApp.modalWindow===alert.window{NSApp.abortModal();alert.window.orderOut(nil)}
        edgeDialog=nil;edgeActive=false;checking=false;reloadFailed=false;marked=[];selecting=false
        if let saveRun {saveRun.committed=[]}else{engine?.close()}
        engine=nil;resetList();failedEdits=[];undoTargets=[:];originalFolders=[:];cloud="正在检查"
        if let replica,replicaPending,!stale,!hasCloudConflict,!replicaConflict,let bytes{
            encryptedUpload=EncryptedUpload(replica,bytes);retryUploadAfter=0
        }
        replica=nil;replicaVerified=false;replicaPending=false;replicaConflict=false;mergeDeferred=false
        syncRetry=false;lastVerified=0;lastStamp=nil;unlockReport=""
        session=UUID();epoch=UUID();clearClipboard();opened=false;busy=false;rows=[];groups=[];password="";bytes=nil
        draft=nil;addingGroup=false;locatedOrigin=nil;query="";chosen="";scope="all";problem="";toast="";stale=false
    }
    func perform(_ op:String,pw:String?=nil,row:Row?=nil,name:String?=nil,ids:[String]?=nil,imports:[FileImport]?=nil,pinRevision:UUID?=nil,fromCloud:Bool=false,complete:((Bool)->Void)?=nil){
        if !opened && edgeActive {complete?(false);return}
        if ["group","edit","star","restore"].contains(op){
            submit(op,row:row,name:name,complete:complete)
            return
        }
        guard !savingChanges,!mergeWriting else{complete?(false);return}
        guard let file,!busy,let worker=workerURL else{complete?(false);return}
        if stale && opened && op != "refresh" {problem=Failure.conflict.rawValue;complete?(false);return}
        let copy=replica,backups=backupDirectory
        let token=session,old=bytes,reading=op=="refresh" || op=="open"
        let when=ProcessInfo.processInfo.systemUptime
        progress=op=="refresh" ? "正在读取最新版本…":reading ? "正在验证密码库…":(op=="trash" || op=="batch") ? "正在移入回收站并复核…":"正在写入并复核…"
        let runtime:VaultSession
        do{
            if let engine {runtime=engine}else{runtime=try VaultSession(worker);engine=runtime}
        }catch{problem=Failure.runtime.rawValue;complete?(false);return}
        let req=Request(op:reading ? "open":op,password:pw ?? password,blob:old,row:row,parent:groups.first{$0.id==scope}?.id ?? groups.first?.id,name:name,ids:ids)
        busy=true;problem="";undoTargets=[:]
        Task {
            do {
                let (result,saved,opening)=try await Task.detached(priority:.userInitiated){()->(Response,Data,VaultOpening?) in
                    if op=="open"{
                        let opened=try VaultOpening.open(req,at:file,using:runtime,fromCloud:fromCloud)
                        return (opened.result,opened.bytes,opened)
                    }
                    var r=req
                    if op != "create" {
                        let current=try copy?.current() ?? Store.read(file,allowConflict:reading)
                        if !reading,let old,current != old {throw Failure.conflict}
                        r.blob=current
                    }
                    if op=="importFiles"{r.files=imports}
                    let result=try runtime.request(r)
                    guard let saved=result.blob ?? r.blob else {throw Failure.verify}
                    return (result,saved,nil)
                }.value
                guard session==token else{complete?(false);return}
                if !reading {
                    try await Task.detached(priority:.userInitiated){
                        try Store.saveWorking(saved,at:file,previous:old,backupDir:backups,replica:copy)
                        if op=="create"{try VaultReplica.forFile(file)?.seed(saved)}
                    }.value
                }else if opening==nil {
                    let same=await Task.detached{(try? Store.read(file,allowConflict:true))==saved}.value
                    guard same else{throw Failure.conflict}
                }
                guard session==token else{complete?(false);return}
                let workspaceStart=ProcessInfo.processInfo.systemUptime
                if op=="open" || op=="create" || (op=="refresh" && groups.first?.id != result.groups.first?.id){
                    let rootID=result.groups.first?.id ?? ""
                    let disk=await Task.detached(priority:.userInitiated){
                        try? LocalStore.open(file:file,rootID:rootID,password:req.password,worker:worker)
                    }.value
                    guard session==token else{complete?(false);return}
                    if let pinRevision,!currentAuth(pinRevision){throw PINIssue.changed}
                    pinSession=nil;pinBlocked=false;masterChecksRemaining=PINPolicy.attempts
                    clearWorkspace()
                    if let disk{readLocalState(disk)}
                    else{localWarning="本机恢复库无法打开，队列写入已暂停。请检查空间或本机恢复密钥。"}
                }
                if let opening{
                    encryptedUpload=nil;replica=opening.replica;replicaPending=opening.pending;replicaVerified=false
                    let spent=ProcessInfo.processInfo.systemUptime-workspaceStart
                    unlockReport=(opening.cached ? "本机副本":opening.replica==nil ? "本机文件":"iCloud 文件") +
                        String(format:" · 读取复核 %.2f 秒 · 主库 %.2f 秒 · 恢复库 %.2f 秒",opening.readSeconds,opening.verifySeconds,spent)
                }else if op=="create"{replica=VaultReplica.forFile(file)}
                else if !reading{markReplicaSaved()}
                if !reading{didSave()}
                bytes=saved;password=req.password;groups=result.groups;format=result.version
                rows=Self.sortedRows(result.rows)
                opened=true;creating=false;draft=nil;addingGroup=false;stale=replica==nil && reading && (try? Store.trusted(file))==nil
                if !stale && replica==nil {syncShortcuts(rows,file:file)}
                if op=="group" {filter(result.selected ?? "all")}
                else if let id=result.selected,!id.isEmpty {
                    if op=="importFiles" {filter("files")}
                    if op=="edit" || op=="restore" {filter("all")}
                    chosen=id
                }
                if scope.hasPrefix("#") && !tags.contains(String(scope.dropFirst())){filter("all")}
                UserDefaults.standard.set(file.path,forKey:"last")
                if op=="batch" {selecting=false;marked=[]}
                reloadFailed=false
                lastStamp=replica != nil ? nil:try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
                last=ProcessInfo.processInfo.systemUptime
                if !reading {
                    cloud="已写入本机，检查同步"
                    let elapsed=String(format:"%.1f",ProcessInfo.processInfo.systemUptime-when)
                    message("本机已保存并复核 · "+elapsed+" 秒")
                }else if op=="refresh"{originalFolders=[:];message("已读取最新版本")}
                if replica != nil{cloud=replicaPending ? "本机已保存 · 待同步":"已从本机打开 · 核对中"}
                busy=false
                if op=="open",creation != nil {
                    do{try presentCreation()}catch{problem="无法打开新建窗口，请检查密码库状态。"}
                }
                refreshCloud()
                complete?(true)
            }catch{
                guard session==token else{complete?(false);return}
                engine?.close();engine=nil
                if op=="refresh"{reloadFailed=true;stale=true}
                problem=(error as? PINIssue)?.message ?? (error as? Failure ?? .disk).rawValue
                if error as? Failure == .conflict {stale=true}
            busy=false;complete?(false)
            }
        }
    }
    func start(){
        guard !started else{return};started=true;observeDisplays();refreshLid();startBrowser()
        #if !TESTING
        networkAvailable=false
        network.pathUpdateHandler={ [weak self] path in
            Task{@MainActor in
                guard let self else{return}
                self.networkAvailable=path.status == .satisfied
                if !self.opened{self.resumeEncryptedUpload()}
                if self.replica != nil {
                    self.replicaVerified=false
                    self.refreshCloud()
                }
            }
        }
        network.start(queue:DispatchQueue(label:"Cove.connectivity"))
        #endif
        NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.scrollWheel]){[weak self] e in
            guard let self else{return e}
            self.last=ProcessInfo.processInfo.systemUptime
            if self.opened,self.reviewPanel==nil,self.fillPanel==nil,self.quickWindow?.isVisible != true,!self.managingBackups,NSApp.keyWindow !== self.settingsWindow,NSApp.modalWindow==nil,self.draft==nil,!self.addingGroup,!self.busy,NSApp.keyWindow?.attachedSheet==nil,e.type == .keyDown {
                if e.keyCode==125 || e.keyCode==126 {self.move(e.keyCode==125 ? 1:-1);return nil}
                if e.modifierFlags.contains(.command),e.charactersIgnoringModifiers?.lowercased()=="c",let r=self.selected,!r.bin,!r.isNote,!r.isFile {
                    if let t=NSApp.keyWindow?.firstResponder as? NSTextView,t.selectedRange.length>0{return e}
                    if let k=r.kube{self.copy(k.example)}
                    else if r.kind=="API Key" && !r.api.single {
                        if r.api.custom {
                            if let field=r.api.onlySecret {self.copy(e.modifierFlags.contains(.shift) ? field.name:field.value)}
                            else{self.message("请在详情中选择要复制的字段。")}
                        }
                        else {self.copy(e.modifierFlags.contains(.shift) ? r.api.identifier:r.secret)}
                    }
                    else if e.modifierFlags.contains(.shift){self.copy(self.account(r))}
                    else if let s=self.resolved(r){self.copy(s)}
                    return nil
                }
            }
            return e
        }
        let timer=Timer(timeInterval:2,repeats:true){[weak self] _ in Task{@MainActor in
            guard let self else{return}
            if self.pinSession != nil || self.lid.down{self.refreshLid()}
            guard self.opened else{self.resumeEncryptedUpload();return}
            if ProcessInfo.processInfo.systemUptime-self.last>=Double(CoveDefaults.idleMinutes*60) {self.idleLock();return}
            if self.approvals.grants.contains(where:{!$0.active()}){self.approvals.grants.removeAll{!$0.active()}}
            self.refreshReminders()
            self.refreshCloud()
        }}
        RunLoop.main.add(timer,forMode:.common)
        for n in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification]{
            NSWorkspace.shared.notificationCenter.addObserver(forName:n,object:nil,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.lock()}}
        }
        DistributedNotificationCenter.default().addObserver(forName:.init("com.apple.screenIsLocked"),object:nil,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.lock()}}
        NotificationCenter.default.addObserver(forName:NSApplication.willTerminateNotification,object:nil,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.lock()}}
    }
}

import SwiftUI

@MainActor final class QuitGuard:NSObject,NSApplicationDelegate {
    weak var library:Library?
    private(set) var statusMenu:StatusMenu?
    func install(_ model:Library,showMain:@escaping ()->Void){
        guard statusMenu==nil else{return}
        library=model
        model.showMainForEntry=showMain
        statusMenu=StatusMenu(model,showMain:showMain)
        QuickAccess.shared.install(model,open:showMain)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{false}
    func applicationWillTerminate(_ notification:Notification){library?.clearApprovalSession()}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if let library,library.opened,(!library.flushNote() || library.draftWarning || !library.failedEdits.isEmpty){
            library.problem="仍有未保护的编辑，请先保存再退出。"
            NSApp.activate(ignoringOtherApps:true)
            return .terminateCancel
        }
        guard let library,library.savingChanges || library.mergeWriting else{return .terminateNow}
        // Return to the normal event loop so MainActor can finish pending writes.
        library.quitWaiting=true
        return .terminateCancel
    }
}
struct CoveApp:App {
    @NSApplicationDelegateAdaptor(QuitGuard.self) var quitGuard
    @StateObject var lib=Library()
    @Environment(\.openWindow) private var openWindow
    init(){umask(0o077);signal(SIGPIPE,SIG_IGN)}
    private func promptIfReady(){
        let foreground=NSApp.isActive && NSApp.keyWindow?.isVisible==true && NSApp.modalWindow==nil
        if lib.takeWindowUnlock(foreground:foreground){lib.authenticateVault(enroll:false)}
    }
    var body:some Scene {
        Window("Cove",id:"main"){
            Root(m:lib).frame(minWidth:980,minHeight:640).tint(blue)
                .onAppear{
                    quitGuard.install(lib){[openWindow] in
                        NSApp.activate(ignoringOtherApps:true)
                        openWindow(id:"main")
                    }
                    lib.start();lib.windowPresented();promptIfReady()
                }
                .onReceive(NotificationCenter.default.publisher(for:NSWindow.didBecomeKeyNotification)){_ in promptIfReady()}
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in promptIfReady()}
                .onChange(of:lib.opened){_,open in
                    if open && lib.quickOnUnlock{
                        lib.quickOnUnlock=false
                        if lib.canQuick{QuickAccess.shared.toggle()}
                    }
                }
                .onChange(of:lib.savingChanges){_,saving in if !saving{promptIfReady()}}
                .onDisappear{lib.mainWindowClosed()}
        }.defaultSize(width:1190,height:765).windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing:.newItem){
                Button("新建条目"){lib.newRow()}.keyboardShortcut("n").disabled(!lib.opened || lib.quitWaiting || lib.busy || lib.draft != nil)
                Button("选择数据库"){lib.choose(false)}.keyboardShortcut("o").disabled(lib.opened || lib.busy || lib.savingChanges || lib.reviewPanel != nil)
            }
            CommandMenu("密码库"){
                if let panel=lib.reviewPanel{
                    Button("查看待授权请求"){panel.reveal()}
                }
                Button("导入 kubeconfig…"){Task{await lib.reviewKubeImport()}}.disabled(!lib.canImportKube)
                Button("导入本机 SSH 密钥对…"){lib.reviewSSHImport()}.disabled(!lib.canImportSSH)
                Button("快速搜索"){QuickAccess.shared.toggle()}.keyboardShortcut("k")
                Button("查找重复登录…"){lib.duplicatesOpen=true}.disabled(!lib.canMerge)
                Button("后退"){lib.navigate(forward:false)}.keyboardShortcut("[").disabled(lib.past.isEmpty || !lib.canMerge)
                Button("前进"){lib.navigate(forward:true)}.keyboardShortcut("]").disabled(lib.future.isEmpty || !lib.canMerge)
                Button("保存与本机恢复…"){lib.showWorkspace=true}.disabled(!lib.canMerge)
                Button("搜索"){lib.focus+=1}.keyboardShortcut("f").disabled(!lib.opened)
                Button("立即锁定"){lib.lock()}.keyboardShortcut("l").disabled(!lib.opened && lib.reviewPanel==nil)
                Button("合并 iCloud 冲突版本"){lib.previewMerge()}.disabled(!lib.canMerge)
                Button("合并 KDBX 副本…"){lib.pickMerge()}.disabled(!lib.canMerge)
                Button("授权中心…"){lib.managingApprovals=true}.disabled(!lib.canMerge || lib.managingBackups || lib.managingApprovals)
                Button("同步与恢复…"){lib.managingBackups=true}.disabled(!lib.canMerge || lib.managingApprovals)
                Button("打开备份目录"){
                    try? FileManager.default.createDirectory(at:Store.backups,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    NSWorkspace.shared.open(Store.backups)
                }
            }
        }
        Settings{CovePreferences(m:lib).tint(blue)}
    }
}

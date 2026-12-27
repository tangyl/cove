import AppKit
import Combine

/// Owned by the app delegate, not by a window. Neither the menu nor VoiceOver
/// receives the request's command line, account, or target.
@MainActor final class StatusMenu:NSObject {
    let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    private weak var library:Library?
    private let showMain:()->Void
    private var observation:AnyCancellable?

    init(_ library:Library,showMain:@escaping ()->Void){
        self.library=library
        self.showMain=showMain
        super.init()
        guard let button=item.button else{return}
        item.autosaveName="CoveStatus"
        let icon=NSImage(systemSymbolName:"water.waves",accessibilityDescription:"Cove")
        button.image=icon?.withSymbolConfiguration(.init(pointSize:15,weight:.semibold))
        button.imagePosition = .imageLeading
        button.target=self
        button.action=#selector(clicked(_:))
        button.sendAction(on:[.leftMouseUp,.rightMouseUp])
        library.statusItem=item
        observation=library.$opened.combineLatest(library.$reviewPanel.map{$0 != nil}.removeDuplicates())
            .sink { [weak self] opened,pending in self?.update(opened:opened,pending:pending) }
    }
    private func update(opened:Bool,pending:Bool){
        guard let button=item.button else{return}
        let state=opened ? "已解锁":"已锁定"
        let label="Cove · "+state+(pending ? " · 1 项待审批，点击查看":"")
        button.title=(button.image==nil ? "Cove":"")+(pending ? " ❶":"")
        button.toolTip=label
        button.setAccessibilityLabel(label)
    }
    @objc private func clicked(_ button:NSStatusBarButton){
        let event=NSApp.currentEvent
        let alternate=event?.type == .rightMouseUp || event?.modifierFlags.contains(.control)==true
        if !alternate,let panel=library?.reviewPanel{panel.reveal();return}
        item.menu=makeMenu()
        button.performClick(nil)
        item.menu=nil
    }
    func makeMenu()->NSMenu {
        let menu=NSMenu()
        menu.autoenablesItems=false
        guard let library else{return menu}
        func add(_ name:String,_ symbol:String,_ action:Selector?,enabled:Bool=true){
            let entry=menu.addItem(withTitle:name,action:action,keyEquivalent:"")
            entry.target=self
            entry.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
            entry.isEnabled=enabled
        }
        add(library.opened ? "Cove · 已解锁":"Cove · 已锁定",library.opened ? "lock.open":"lock",nil,enabled:false)
        if library.reviewPanel != nil {
            add("查看待审批请求",library.approvalIcon,#selector(showRequest))
        }
        menu.addItem(.separator())
        add("打开 Cove","macwindow",#selector(openMain))
        add("快速搜索","magnifyingglass",#selector(search),enabled:library.reviewPanel==nil)
        if library.opened || library.reviewPanel != nil {
            let lock=library.reviewPanel==nil ? "立即锁定":library.opened ? "锁定并取消审批":"取消待审批请求"
            add(lock,"lock.fill",#selector(lockNow))
        }
        menu.addItem(.separator())
        add("退出 Cove","power",#selector(quit))
        return menu
    }
    @objc private func showRequest(){library?.reviewPanel?.reveal()}
    @objc private func openMain(){showMain()}
    @objc private func search(){QuickAccess.shared.toggle()}
    @objc private func lockNow(){library?.lock()}
    @objc private func quit(){NSApp.terminate(nil)}
}

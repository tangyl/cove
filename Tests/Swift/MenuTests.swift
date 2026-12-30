import SwiftUI

// Use real SwiftUI scene lifetime, AppKit menu actions and review windows.
// No Library.start(), production socket, database access or fingerprint scan.
@main struct MenuTests:App {
    @NSApplicationDelegateAdaptor(QuitGuard.self) var keeper
    @StateObject private var model=Library()
    @Environment(\.openWindow) private var openWindow
    init(){
        setbuf(stdout,nil)
        alarm(18)
        NSApplication.shared.setActivationPolicy(.accessory)
    }
    var body:some Scene{
        Window("MenuFixture",id:"main"){
            Color.clear.frame(width:4,height:4)
                .onAppear{
                    guard keeper.statusMenu==nil else{return}
                    keeper.install(model){[openWindow] in openWindow(id:"main")}
                    Task{@MainActor in await exercise()}
                }
                .onDisappear{model.mainWindowClosed()}
        }.defaultPosition(.bottomTrailing)
        Settings{Color.clear}
    }
    @MainActor private func exercise()async{
        func delay(_ ms:UInt64)async{try? await Task.sleep(nanoseconds:ms*1_000_000)}
        let menu=keeper.statusMenu!,button=menu.item.button!
        let previous=NSWorkspace.shared.frontmostApplication
        func gate()->NSWindow?{NSApp.windows.first{$0.title=="MenuFixture" && $0.isVisible}}
        func panel()->ReviewPanel{
            let w=ReviewPanel(contentRect:.zero,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
            w.alphaValue=0
            return w
        }
        await delay(160)
        let first=gate()!
        first.alphaValue=0
        precondition(model.hasStatusMenu && button.image != nil)
        precondition(!keeper.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        model.file=nil;model.opened=true;model.password="fixture"
        precondition(button.toolTip?.contains("已解锁")==true)
        first.close()
        await delay(240)
        precondition(gate()==nil && model.hasStatusMenu && !model.opened && model.password.isEmpty)
        precondition(button.toolTip?.contains("已锁定")==true)
        // Menu tracking uses a nested event loop. A queued main actor job
        // would be held until the menu had already been dismissed.
        let stop=Timer(timeInterval:0.12,repeats:true){_ in
            MainActor.assumeIsolated{menu.item.menu?.cancelTracking()}
        }
        RunLoop.main.add(stop,forMode:.eventTracking)
        button.performClick(nil)
        stop.invalidate()
        precondition(menu.item.menu==nil)
        let idle=menu.makeMenu()
        idle.performActionForItem(at:idle.indexOfItem(withTitle:"打开 Cove"))
        await delay(250)
        let reopened=gate()!
        reopened.alphaValue=0
        precondition(keeper.statusMenu===menu)
        print("PASS close locks and keeps the menu alive, menu reopens the single SwiftUI window")

        var mock=TouchRequest(title:"CLI",symbol:"terminal",subject:"private-fixture")
        mock.command="secret-fixture";mock.canRemember=true
        let unlocked=panel()
        model.reviewPanel=unlocked
        let request=Task{await unlocked.present(mock,seconds:nil,menuBar:true)}
        await delay(80)
        let state=unlocked.review!
        precondition(unlocked.isVisible && !unlocked.parked && button.title.contains("❶"))
        let visible=[button.title,button.toolTip ?? "",button.accessibilityLabel() ?? ""]+menu.makeMenu().items.map{$0.title}
        precondition(!visible.joined().contains("fixture"))
        state.select(.permanent)
        state.confirm(.permanent)
        let previousScan=state.scan!
        NotificationCenter.default.post(name:NSApplication.willResignActiveNotification,object:NSApp)
        precondition(unlocked.parked && !unlocked.isVisible && state.paused && state.scan==nil)
        state.complete(previousScan,verified:true)
        NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
        await delay(420)
        precondition(unlocked.parked && !unlocked.isVisible && !state.ended)
        button.performClick(nil)
        precondition(unlocked.isVisible && !unlocked.parked && !state.paused)
        precondition(state.scope == .once && state.scan != nil && state.scan !== previousScan)
        unlocked.park()
        model.opened=true;model.touchEnabled=true
        var transferred:UUID?
        unlocked.restartAfterIdleLock={transferred=$0}
        model.mainWindowClosed()
        let denied=await request.value
        precondition(denied==nil && transferred==model.session && !model.opened && model.reviewPanel==nil)
        print("PASS private badge, no activation on app switch, one click resumes only a new one-shot scan, idle transfer")

        let locked=panel()
        model.reviewPanel=locked
        var cleared=0
        let pending=Task{
            await locked.present(mock,seconds:nil,menuBar:true,startParked:true,unlock:{_,_,_ in nil},resetTarget:{cleared+=1})
        }
        await delay(80)
        precondition(locked.parked && !locked.isVisible && reopened.isVisible)
        button.performClick(nil)
        let current=locked.review!,attempt=current.scan!
        precondition(!reopened.isVisible && locked.isVisible)
        current.loading(attempt)
        let details=TouchRequest(title:"CLI",symbol:"terminal",subject:"decrypted")
        current.prepared(details,for:attempt)
        precondition(current.checkingTarget)
        locked.windowDidResignKey(Notification(name:NSWindow.didResignKeyNotification,object:locked))
        precondition(!current.checkingTarget && current.request.subject==mock.subject && cleared==2)
        precondition(locked.parked && !locked.isVisible && reopened.isVisible)
        reopened.close()
        await delay(120)
        precondition(model.reviewPanel===locked && !current.ended && gate()==nil)
        model.touchEnabled=true;model.windowPresented()
        precondition(!model.pendingWindowUnlock)
        button.performClick(nil)
        precondition(locked.isVisible && !current.checkingTarget && current.scan !== attempt)
        current.allowOnce()
        precondition(!current.ended)
        locked.park()
        var fds=[Int32](repeating:0,count:2)
        precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&fds)==0)
        let peer=FileHandle(fileDescriptor:fds[0],closeOnDealloc:true)
        let monitor=locked.watchPeer(peer)
        close(fds[1])
        let result=await pending.value
        monitor.cancel()
        model.reviewPanel=nil
        precondition(result==nil && !button.title.contains("❶") && gate()==nil)
        print("PASS parked request forgets target, survives gate close and cancels on disconnect without reopening the gate")

        let timed=panel()
        let short=Task{await timed.present(mock,seconds:0.25,menuBar:true,startParked:true)}
        await delay(55)
        timed.park()
        precondition(!timed.parked && timed.isVisible)
        let expired=await short.value
        precondition(expired==nil && !timed.isVisible)
        print("PASS bounded operations retain their original timeout")

        func waitForKey(_ window:ReviewPanel) async{
            for _ in 0..<100{
                if window.isKeyWindow && NSApp.isActive && window.isVisible{
                    if window.review?.paused==true{window.review?.resumeOnce()}
                    return
                }
                await delay(20)
            }
            print("Review activation",window.isKeyWindow,NSApp.isActive,window.isVisible,window.isMiniaturized,NSApp.modalWindow != nil)
            preconditionFailure("No foreground review panel")
        }
        var directPreview=mock
        directPreview.touchApprovesCommand=true
        directPreview.canRemember=false
        let pinPrompt=panel()
        let verify:ReviewPanel.VerifyPIN={input in
            guard input=="059271" else{throw PINIssue.denied(4)}
            return "test-only"
        }
        let approval=Task{await pinPrompt.present(mock,seconds:5,pin:verify)}
        await waitForKey(pinPrompt)
        let verifyState=pinPrompt.review!,firstTry=verifyState.scan!
        verifyState.submitPIN?(firstTry,"wrong")
        await delay(120)
        precondition(!verifyState.pinError.isEmpty && !verifyState.ended)
        verifyState.select(.permanent)
        verifyState.submitPIN?(firstTry,"059271")
        precondition(!verifyState.ended && verifyState.scan==nil)
        verifyState.confirm(.permanent)
        verifyState.submitPIN?(verifyState.scan!,"059271")
        let authorized=await approval.value
        precondition(authorized == .permanent)
        let one=panel()
        let once=Task{
            await one.present(directPreview,seconds:5,pin:verify,unlock:{_,_,password in
                precondition(password=="test-only")
                return details
            })
        }
        await waitForKey(one)
        let single=one.review!
        single.submitPIN?(single.scan!,"059271")
        await delay(150)
        precondition(single.checkingTarget && !single.ended && single.scope == .once)
        single.allowOnce()
        let choice=await once.value
        precondition(choice == .once)
        print("PASS PIN retries, scope change invalidation, explicit permanent choice and separate locked approval")
        let bound=Data(UUID().uuidString.utf8)
        let record=try! PINRecord.seal(UUID().uuidString,pin:"824605",binding:bound,lidOnly:true)
        model.pinSession=PINSession(record,binding:bound)
        model.touchEnabled=true;model.testLid = .external;model.refreshLid()
        precondition(model.usingPIN && model.reviewPIN != nil)
        let clamshell=panel()
        model.edgeActive=true;model.reviewPanel=clamshell
        let pendingLid=Task{await clamshell.present(mock,seconds:5,pin:model.reviewPIN)}
        await waitForKey(clamshell)
        let checking=clamshell.review!
        checking.submitPIN?(checking.scan!,"824605")
        model.testLid = .open;model.refreshLid()
        let interrupted=await pendingLid.value
        precondition(interrupted==nil && !clamshell.isVisible && model.touchUnlockReady && model.reviewPIN==nil)
        model.edgeActive=false;model.reviewPanel=nil
        print("PASS reopening cancels the live PIN approval panel and restores Touch ID")
        let directPanel=panel()
        var scans=0
        directPanel.testPrepare=true
        let direct=await directPanel.present(directPreview,seconds:5,unlock:{state,attempt,password in
            scans+=1
            precondition(password==nil && state.directTouch && !state.checkingTarget && state.scope == .once)
            state.loading(attempt)
            await delay(60)
            return details
        })
        precondition(direct == .once && scans==1 && !directPanel.isVisible && directPanel.review==nil)
        print("PASS simulated foreground Touch ID approves one command without a second button")
        if NSApp.isActive{previous?.activate(options:[])}
        exit(0)
    }
}

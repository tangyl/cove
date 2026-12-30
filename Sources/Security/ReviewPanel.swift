import SwiftUI
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// A normal key panel lets the main run loop service cancellation, CLI status
/// and vault locking while the embedded system biometric prompt is active.
@MainActor final class ReviewPanel:NSPanel,NSWindowDelegate {
    private(set) var review:ReviewState?
    typealias Unlock = @MainActor (ReviewState,ReviewState.Scan,String?) async -> TouchRequest?
    typealias VerifyPIN = @MainActor (String) async throws -> String
    private var unlock:Unlock?
    private var preparing:Task<Void,Never>?
    private var started:ReviewState.Scan?
    private weak var glyph:LAAuthenticationView?
    private var timeout:Timer?
    private var targetExpiry:Task<Void,Never>?
    var restartAfterIdleLock:((UUID)->Void)?
    private(set) var waitsForCaller=false
    private(set) var parked=false
    private var canPark=false
    private var hiddenGates=[NSWindow]()
    private var returnTo:NSRunningApplication?
    private var deadline=TimeInterval.zero
    private var continuation:CheckedContinuation<ApprovalScope?,Never>?
    private(set) var unavailable=false

    #if TESTING
    // The test target cannot trigger the user's fingerprint sensor.
    var testScan:((ReviewState,ReviewState.Scan)->Void)?
    var testPrepare=false
    #endif

    override var canBecomeKey:Bool{true}
    override func cancelOperation(_ sender:Any?){review?.cancel()}
    func windowWillClose(_ notification:Notification){review?.cancel()}
    func windowDidResignKey(_ notification:Notification){lostFocus()}
    func windowDidBecomeKey(_ notification:Notification){startIfReady()}
    @objc private func activated(_ note:Notification){
        guard NSApp.isActive,review != nil,!parked else{return}
        if !isKeyWindow && NSApp.modalWindow==nil{makeKeyAndOrderFront(nil)}
        startIfReady()
    }
    @objc private func deactivating(_ note:Notification){lostFocus()}
    @objc private func changedSpace(_ note:Notification){
        if canPark && !isOnActiveSpace{park()}
    }
    private func lostFocus(){
        if canPark{park()}else{pauseScan()}
    }
    func park(){
        guard canPark,!parked,let review,!review.ended else{return}
        parked=true
        returnTo=nil
        pauseScan()
        orderOut(nil)
        restoreGates()
    }
    private func restoreGates(){
        for window in hiddenGates where !window.isVisible{window.orderBack(nil)}
        hiddenGates=[]
    }

    private func pauseScan(){
        targetExpiry?.cancel();targetExpiry=nil
        preparing?.cancel();preparing=nil
        review?.pause()
        started=nil
        glyph=nil
    }
    func reveal(){
        guard let state=review,!state.ended,NSApp.modalWindow==nil else{return}
        parked=false
        if waitsForCaller,state.paused{state.resumeOnce()}
        showPanel()
    }
    private func showPanel(){
        // Only hide visible locked windows during the actual review. A gate
        // that was closed before the request must never be recreated.
        if review?.locked==true,hiddenGates.isEmpty{
            if let app=NSWorkspace.shared.frontmostApplication,app.processIdentifier != getpid(){returnTo=app}
            hiddenGates=NSApp.windows.filter{$0.isVisible && $0.canBecomeMain && !$0.isMiniaturized && $0 !== self}
            for window in hiddenGates{window.orderOut(nil)}
        }
        NSApp.activate(ignoringOtherApps:true)
        makeKeyAndOrderFront(nil)
        startIfReady()
        guard waitsForCaller else{return}
        // If the system denied activation, allow a click on a passive card.
        // A focus change, parking or cancellation wins over this fallback.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35){[weak self,weak state=review] in
            guard let self,let state,self.review===state,!state.ended,!self.parked else{return}
            if self.foreground{self.startIfReady()}
            else if !state.paused{
                self.pauseScan()
                self.orderFrontRegardless()
            }
        }
    }
    func watchPeer(_ socket:FileHandle)->Task<Void,Never>{
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:750_000_000)
                guard !Task.isCancelled,let self,self.review != nil else{return}
                if !LocalLink.waiting(socket){self.cancelOperation(nil);return}
            }
        }
    }
    @objc private func expired(_ timer:Timer){review?.cancel()}

    private var foreground:Bool{
        !parked && isKeyWindow && NSApp.isActive && isVisible && !isMiniaturized && NSApp.modalWindow==nil
    }
    private func attached(_ attempt:ReviewState.Scan,_ icon:LAAuthenticationView){
        guard review?.scan===attempt else{return}
        glyph=icon
        startIfReady()
    }
    private func startIfReady(){
        guard let state=review,state.submitPIN==nil,!state.paused,let attempt=state.scan,attempt !== started,
              let glyph,glyph.context===attempt.context,glyph.window===self,foreground else{return}
        guard ProcessInfo.processInfo.systemUptime<deadline else{state.cancel();return}
        started=attempt
        // Render the operation and selected grant scope before arming the sensor.
        contentView?.layoutSubtreeIfNeeded()
        displayIfNeeded()
        #if TESTING
        if testPrepare,let unlock{prepareTarget(state,attempt,unlock:unlock,password:nil)}
        else{testScan?(state,attempt)}
        #else
        let ctx=attempt.context
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .touchID else{
            unavailable=true
            state.cancel()
            return
        }
        if let unlock {
            // The live scan is tied to the displayed action and its review mode.
            ctx.localizedReason=state.directTouch ? "允许 Cove 执行当前命令，仅限这一次":"解锁本次 Cove 请求，核对目标后再确认"
            prepareTarget(state,attempt,unlock:unlock,password:nil)
            return
        }
        let reason="Cove · "+state.request.title+" · "+attempt.scope.rawValue
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,localizedReason:reason){[weak self,weak attempt] ok,_ in
            Task{@MainActor in
                guard let self,let attempt,self.review?.scan===attempt else{return}
                guard self.foreground else{self.pauseScan();return}
                self.review?.complete(attempt,verified:ok &&
                    self.glyph?.context===attempt.context && self.glyph?.window===self)
            }
        }
        #endif
    }
    private func prepareTarget(_ state:ReviewState,_ attempt:ReviewState.Scan,unlock:@escaping Unlock,password:String?){
        preparing=Task { [weak self,weak state] in
            guard let state,!Task.isCancelled else{return}
            let details=await unlock(state,attempt,password)
            guard !Task.isCancelled,let self,self.review===state,state.scan===attempt else{return}
            guard self.foreground else{self.pauseScan();return}
            guard let details,ProcessInfo.processInfo.systemUptime<self.deadline else{state.cancel();return}
            state.prepared(details,for:attempt)
            guard state.checkingTarget,self.review===state else{return}
            // A pending request can wait indefinitely. Decrypted target
            // details are still short-lived, even in the foreground.
            self.targetExpiry=Task { [weak self,weak state] in
                try? await Task.sleep(nanoseconds:300_000_000_000)
                guard !Task.isCancelled,let state,state.checkingTarget,self?.review===state else{return}
                self?.pauseScan()
            }
        }
    }

    private func submitPIN(_ attempt:ReviewState.Scan,_ input:String,verify:@escaping VerifyPIN){
        guard let state=review,state.scan===attempt,!state.pinChecking,!state.preparing,
              !state.paused,foreground,ProcessInfo.processInfo.systemUptime<deadline else{return}
        state.pinChecking=true;state.pinError=""
        preparing=Task{[weak self,weak state] in
            guard let self,let state,!Task.isCancelled else{return}
            do{
                let password=try await verify(input)
                guard !Task.isCancelled,self.review===state,state.scan===attempt else{return}
                guard self.foreground,ProcessInfo.processInfo.systemUptime<self.deadline else{self.pauseScan();return}
                if let unlock=self.unlock{
                    state.loading(attempt)
                    self.prepareTarget(state,attempt,unlock:unlock,password:password)
                }else{state.complete(attempt,verified:true)}
            }catch{
                guard self.review===state,state.scan===attempt else{return}
                state.pinChecking=false
                if let issue=error as? PINIssue,case .denied=issue{state.pinError=issue.message}
                else{state.cancel()}
            }
        }
    }

    private func resolve(_ scope:ApprovalScope?){
        guard let completion=continuation else{return}
        continuation=nil
        let valid=foreground && ProcessInfo.processInfo.systemUptime<deadline
        timeout?.invalidate();timeout=nil
        let center=NotificationCenter.default
        center.removeObserver(self,name:NSApplication.didBecomeActiveNotification,object:NSApp)
        center.removeObserver(self,name:NSApplication.willResignActiveNotification,object:NSApp)
        NSWorkspace.shared.notificationCenter.removeObserver(self,name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
        preparing?.cancel();preparing=nil;unlock=nil
        targetExpiry?.cancel();targetExpiry=nil;restartAfterIdleLock=nil
        delegate=nil
        review=nil;started=nil;glyph=nil
        orderOut(nil)
        restoreGates()
        contentView=nil
        if valid,NSApp.isActive{returnTo?.activate(options:[])}
        returnTo=nil
        completion.resume(returning:valid ? scope:nil)
    }
    func present(_ data:TouchRequest,seconds:TimeInterval?=TouchRequest.timeout,
                 menuBar:Bool=false,startParked:Bool=false,
                 pin:VerifyPIN?=nil,unlock:Unlock?=nil,resetTarget:(()->Void)?=nil)async->ApprovalScope?{
        guard continuation==nil,!Task.isCancelled,NSApp.modalWindow==nil else{return nil}
        self.unlock=unlock
        let state=ReviewState(data,locked:unlock != nil)
        if let pin{
            state.submitPIN={ [weak self] attempt,input in self?.submitPIN(attempt,input,verify:pin) }
        }
        state.resetTarget=resetTarget
        review=state
        unavailable=false
        state.finish={ [weak self] result in self?.resolve(result) }
        title="Cove · 操作审批";titleVisibility = .hidden;titlebarAppearsTransparent=true
        isReleasedWhenClosed=false;isMovableByWindowBackground=false;sharingType = .none
        waitsForCaller=seconds==nil
        canPark=waitsForCaller && menuBar
        parked=false
        hidesOnDeactivate = !waitsForCaller
        level=waitsForCaller ? .floating:.normal
        collectionBehavior=waitsForCaller && !canPark ? [.canJoinAllSpaces,.fullScreenAuxiliary]:[.moveToActiveSpace,.fullScreenAuxiliary]
        delegate=self
        let height:CGFloat=unlock != nil ? 565:data.canRemember ? 462:(data.details.isEmpty ? 365:422)
        let size=NSSize(width:602,height:min(height+(pin==nil ? 0:52),(NSScreen.main?.visibleFrame.height ?? 640)-44))
        let later:(()->Void)?=canPark ? { [weak self] in self?.park() }:nil
        let view=TouchReview(state:state,expires:seconds.map{Date().addingTimeInterval($0)},later:later){
            [weak self] attempt,icon in self?.attached(attempt,icon)
        }
        let host=NSHostingView(rootView:view.ignoresSafeArea().frame(width:size.width,height:size.height))
        host.sizingOptions=[]
        contentView=host
        setContentSize(size)
        center()
        return await withTaskCancellationHandler {
            await withCheckedContinuation{resume in
                continuation=resume
                deadline=seconds.map{ProcessInfo.processInfo.systemUptime+$0} ?? .infinity
                if let seconds {
                    let timer=Timer(timeInterval:seconds,target:self,selector:#selector(expired(_:)),userInfo:nil,repeats:false)
                    timeout=timer
                    RunLoop.main.add(timer,forMode:.common)
                }
                // A CLI request can arrive while another application is active.
                // Becoming key and becoming active are independent AppKit events.
                let center=NotificationCenter.default
                center.addObserver(self,selector:#selector(activated(_:)),name:NSApplication.didBecomeActiveNotification,object:NSApp)
                center.addObserver(self,selector:#selector(deactivating(_:)),name:NSApplication.willResignActiveNotification,object:NSApp)
                if canPark {
                    NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(changedSpace(_:)),name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
                    if startParked{park();return}
                }
                showPanel()
            }
        } onCancel:{
            Task{@MainActor in state.cancel()}
        }
    }
}

extension Library {
    var reviewPIN:ReviewPanel.VerifyPIN?{
        guard offersPIN else{return nil}
        return { [weak self] value in
            guard let self,self.edgeActive else{throw PINIssue.unavailable}
            return try await self.validatePIN(value)
        }
    }
    /// The caller owns edgeActive and revalidates its own target after returning.
    func reviewWithTouch(_ data:TouchRequest,connection:FileHandle?=nil,
                         restartAfterIdleLock:((UUID)->Void)?=nil)async->ApprovalScope?{
        guard opened,edgeActive,!busy,!quitWaiting,draft==nil,reviewPanel==nil,NSApp.modalWindow==nil else{return nil}
        refreshLid()
        if offersPIN && !usingPIN{problem=PINIssue.unavailable.message;return nil}
        let token=session,revision=authRevision
        let panel=ReviewPanel(contentRect:.zero,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        reviewPanel=panel
        if connection != nil{panel.restartAfterIdleLock=restartAfterIdleLock}
        let monitor=connection.map{panel.watchPeer($0)}
        defer{monitor?.cancel();if reviewPanel===panel{reviewPanel=nil}}
        let result=await panel.present(data,seconds:connection==nil ? TouchRequest.timeout:nil,menuBar:hasStatusMenu,pin:reviewPIN)
        guard session==token,currentAuth(revision),opened,reviewPanel===panel,!Task.isCancelled,!busy,!quitWaiting,draft==nil else{return nil}
        if panel.unavailable{problem="Touch ID 不可用，未批准本次操作。请检查系统指纹设置。"}
        return result
    }
}

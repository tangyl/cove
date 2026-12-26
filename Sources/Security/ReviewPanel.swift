import SwiftUI
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// A normal key panel lets the main run loop service cancellation, CLI status
/// and vault locking while the embedded system biometric prompt is active.
@MainActor final class ReviewPanel:NSPanel,NSWindowDelegate {
    private(set) var review:ReviewState?
    private var started:ReviewState.Scan?
    private weak var glyph:LAAuthenticationView?
    private var timeout:Timer?
    private var deadline=TimeInterval.zero
    private var continuation:CheckedContinuation<ApprovalScope?,Never>?
    private(set) var unavailable=false

    #if TESTING
    // The test target cannot trigger the user's fingerprint sensor.
    var testScan:((ReviewState,ReviewState.Scan)->Void)?
    #endif

    override var canBecomeKey:Bool{true}
    override func cancelOperation(_ sender:Any?){review?.cancel()}
    func windowWillClose(_ notification:Notification){review?.cancel()}
    func windowDidResignKey(_ notification:Notification){pauseScan()}
    func windowDidBecomeKey(_ notification:Notification){startIfReady()}
    @objc private func activated(_ note:Notification){
        guard NSApp.isActive,review != nil else{return}
        if !isKeyWindow && NSApp.modalWindow==nil{makeKeyAndOrderFront(nil)}
        startIfReady()
    }
    @objc private func deactivating(_ note:Notification){pauseScan()}

    private func pauseScan(){
        review?.pause()
        started=nil
        glyph=nil
    }
    func reveal(){
        guard review != nil,NSApp.modalWindow==nil else{return}
        NSApp.activate(ignoringOtherApps:true)
        makeKeyAndOrderFront(nil)
    }
    @objc private func expired(_ timer:Timer){review?.cancel()}

    private var foreground:Bool{
        isKeyWindow && NSApp.isActive && isVisible && !isMiniaturized && NSApp.modalWindow==nil
    }
    private func attached(_ attempt:ReviewState.Scan,_ icon:LAAuthenticationView){
        guard review?.scan===attempt else{return}
        glyph=icon
        startIfReady()
    }
    private func startIfReady(){
        guard let state=review,!state.paused,let attempt=state.scan,attempt !== started,
              let glyph,glyph.context===attempt.context,glyph.window===self,foreground else{return}
        guard ProcessInfo.processInfo.systemUptime<deadline else{state.cancel();return}
        started=attempt
        // Render the operation and selected grant scope before arming the sensor.
        contentView?.layoutSubtreeIfNeeded()
        displayIfNeeded()
        #if TESTING
        testScan?(state,attempt)
        #else
        let ctx=attempt.context
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .touchID else{
            unavailable=true
            state.cancel()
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
    private func resolve(_ scope:ApprovalScope?){
        guard let completion=continuation else{return}
        continuation=nil
        let valid=foreground && ProcessInfo.processInfo.systemUptime<deadline
        timeout?.invalidate();timeout=nil
        let center=NotificationCenter.default
        center.removeObserver(self,name:NSApplication.didBecomeActiveNotification,object:NSApp)
        center.removeObserver(self,name:NSApplication.willResignActiveNotification,object:NSApp)
        delegate=nil
        review=nil;started=nil;glyph=nil
        orderOut(nil)
        contentView=nil
        completion.resume(returning:valid ? scope:nil)
    }
    func present(_ data:TouchRequest,seconds:TimeInterval=TouchRequest.timeout)async->ApprovalScope?{
        guard continuation==nil,!Task.isCancelled,NSApp.modalWindow==nil else{return nil}
        let state=ReviewState(data)
        review=state
        unavailable=false
        state.finish={ [weak self] result in self?.resolve(result) }
        title="Cove · 操作审批";titleVisibility = .hidden;titlebarAppearsTransparent=true
        isReleasedWhenClosed=false;isMovableByWindowBackground=false;sharingType = .none
        hidesOnDeactivate=true
        collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        delegate=self
        let height:CGFloat=data.canRemember ? 462:(data.details.isEmpty ? 365:422)
        let size=NSSize(width:602,height:min(height,(NSScreen.main?.visibleFrame.height ?? 640)-44))
        let view=TouchReview(state:state,expires:Date().addingTimeInterval(seconds)){[weak self] attempt,icon in self?.attached(attempt,icon)}
        let host=NSHostingView(rootView:view.ignoresSafeArea().frame(width:size.width,height:size.height))
        host.sizingOptions=[]
        contentView=host
        setContentSize(size)
        center()
        return await withTaskCancellationHandler {
            await withCheckedContinuation{resume in
                continuation=resume
                deadline=ProcessInfo.processInfo.systemUptime+seconds
                let timer=Timer(timeInterval:seconds,target:self,selector:#selector(expired(_:)),userInfo:nil,repeats:false)
                timeout=timer
                RunLoop.main.add(timer,forMode:.common)
                // A CLI request can arrive while another application is active.
                // Becoming key and becoming active are independent AppKit events.
                let center=NotificationCenter.default
                center.addObserver(self,selector:#selector(activated(_:)),name:NSApplication.didBecomeActiveNotification,object:NSApp)
                center.addObserver(self,selector:#selector(deactivating(_:)),name:NSApplication.willResignActiveNotification,object:NSApp)
                NSApp.activate(ignoringOtherApps:true)
                makeKeyAndOrderFront(nil)
                startIfReady()
            }
        } onCancel:{
            Task{@MainActor in state.cancel()}
        }
    }
}

extension Library {
    /// The caller owns edgeActive and revalidates its own target after returning.
    func reviewWithTouch(_ data:TouchRequest)async->ApprovalScope?{
        guard opened,edgeActive,!busy,!quitWaiting,draft==nil,reviewPanel==nil,NSApp.modalWindow==nil else{return nil}
        let token=session
        let panel=ReviewPanel(contentRect:.zero,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        reviewPanel=panel
        defer{if reviewPanel===panel{reviewPanel=nil}}
        let result=await panel.present(data)
        guard session==token,opened,reviewPanel===panel,!Task.isCancelled,!busy,!quitWaiting,draft==nil else{return nil}
        if panel.unavailable{problem="Touch ID 不可用，未批准本次操作。请检查系统指纹设置。"}
        return result
    }
}

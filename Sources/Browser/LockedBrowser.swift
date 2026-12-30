import AppKit
import LocalAuthentication

extension Library {
    func lockedBrowser(_ origin:String,_ peer:FileHandle,prepare:Bool,submission:BrowserSubmission?)async{
        func fail(_ reason:String){try? PipeIO.send(["error":reason],peer)}
        refreshLid()
        guard replicaReady,canReviewLocked,let file,let worker=workerURL,httpsOrigin(origin)==origin,
              !paused(.browser),NSApp.modalWindow==nil,LocalLink.waiting(peer) else{
            return fail("请先在 Cove 解锁并启用 "+authName+"，检查浏览器授权或完成当前操作。")
        }
        let token=session,revision=authRevision,store=touchStore,ctx=LAContext()
        var deadline=TimeInterval.infinity
        ctx.localizedFallbackTitle=""
        ctx.localizedReason="为 "+origin+(prepare ? " 保存或更新一次登录信息":" 填充一次登录信息")+"，密码库保持锁定"
        ctx.touchIDAuthenticationAllowableReuseDuration=0
        pendingWindowUnlock=false;edgeActive=true;edgeContext=ctx
        func current()->Bool{
            replicaReady && session==token && currentAuth(revision) && edgeActive && edgeContext===ctx && !opened && !busy && !creating &&
            !savingChanges && !mergeWriting && !stale && !quitWaiting && quickUnlockReady &&
            self.file==file && !paused(.browser) && !Task.isCancelled &&
            ProcessInfo.processInfo.systemUptime<deadline && LocalLink.waiting(peer) &&
            (try? LocalLink.verify(peer.fileDescriptor)) != nil
        }
        defer{
            ctx.invalidate()
            if edgeContext===ctx{edgeContext=nil;edgeActive=false}
        }
        let input:BrowserSubmission?
        do{
            input=prepare ? try await lockedBrowserInput(origin,peer,submission:submission,current:current):nil
        }catch{return fail("网页未确认提交或连接已变化，未写入。")}
        deadline=ProcessInfo.processInfo.systemUptime+150
        let monitor=Task{[weak self] in
            while !Task.isCancelled{
                try? await Task.sleep(nanoseconds:400_000_000)
                guard !Task.isCancelled,let self,self.edgeContext===ctx else{return}
                if !LocalLink.waiting(peer) || ProcessInfo.processInfo.systemUptime>=deadline {
                    ctx.invalidate()
                    self.fillPanel?.cancelOperation(nil)
                    return
                }
            }
        }
        defer{monitor.cancel()}
        guard current() else{return fail("连接已变化，请重试。")}
        do{
            // Keep the master password out of the async picker frame.
            func authenticated<T>(_ build:@escaping (String)throws->T)async throws->T{
                let password:String
                if offersPIN{
                    password=try await browserPIN(origin,peer,reason:ctx.localizedReason,current:current)
                }else{
                    #if TESTING
                    guard let value=testBrowserUnlock?(origin) else{throw Failure.invalid}
                    password=value
                    #else
                    guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),
                          ctx.biometryType == .touchID else{throw Failure.invalid}
                    password=try await Task.detached(priority:.userInitiated){
                        try store.load(file).unlock(file,context:ctx)
                    }.value
                    #endif
                }
                guard current() else{throw Failure.conflict}
                let work=Task.detached(priority:.userInitiated){
                    try build(password)
                }
                return try await withTaskCancellationHandler{try await work.value}onCancel:{work.cancel()}
            }
            if let input{
                let edit=try await authenticated{try LockedSave(origin:origin,file:file,worker:worker,password:$0,input:input)}
                try await confirmLockedSave(edit,peer,deadline:deadline,current:current)
                return
            }
            let fill=try await authenticated{try LockedFill(origin:origin,file:file,worker:worker,password:$0)}
            defer{fill.decline()}
            guard current(),browserInFront else{return fail("请回到原来的 Edge 页面重新发起。")}
            guard !fill.options.isEmpty else{return fail("没有匹配的有效 HTTPS 登录。")}
            var selected:String?
            if FillOption.directID(fill.options)==nil{
                selected=await pickLogin(origin,file,fill.options,connection:peer)
                guard selected != nil else{return fail("填充已取消。")}
            }
            try fill.deliver(selected,to:peer){current() && self.browserInFront}
        }catch is CancellationError{fail("已取消。")}
        catch let issue as PINIssue{fail(issue.message)}
        catch Failure.referenced{fail("此登录引用其他条目或需要手动核对，请在 Cove 编辑。")}
        catch Failure.conflict{fail("连接或密码库已变化，请核对后重试。")}
        catch{fail(prepare ? "未能确认保存结果，请在 Cove 核对。":"本机验证已取消或无法完成本次填充，请检查 Cove。")}
    }
    var browserInFront:Bool{
        #if TESTING
        if let testBrowserInFront{return testBrowserInFront()}
        #endif
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier=="com.microsoft.edgemac"
    }
}

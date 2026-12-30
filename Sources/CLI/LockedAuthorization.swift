import AppKit
import CryptoKit
import LocalAuthentication

extension Library {
    var canReviewLocked:Bool{
        !opened && quickUnlockReady && file != nil && workerURL != nil && !creating &&
        !busy && !savingChanges && !mergeWriting && !quitWaiting && !stale &&
        !edgeActive && reviewPanel==nil && vaultContext==nil && !managingBackups &&
        !managingApprovals && draft==nil && !addingGroup && password.isEmpty &&
        rows.isEmpty && bytes==nil && engine==nil && approvalDisk==nil
    }

    func lockedTool(_ query:Msg,connection:FileHandle,announced:Bool=false)async{
        do{
            // Drop the approval session before waiting for a long-running tool.
            if let (process,agent)=try await reviewLockedTool(query,connection:connection,announced:announced){
                let ok=await Task.detached{
                    process.waitUntilExit()
                    return process.terminationStatus==0
                }.value
                try PipeIO.send([ok ? "status":"error":ok ? (agent ? "已加入 ssh-agent · 5 分钟":"已完成授权程序"):"执行失败，请检查程序或代理。"],connection)
            }
        }catch let issue as BindingIssue{
            try? PipeIO.send(["error":issue.message],connection)
        }catch{
            try? PipeIO.send(["error":"未交付凭据。请检查程序绑定、密码库、调用来源和本机审批记录。"],connection)
        }
    }

    private func reviewLockedTool(_ query:Msg,connection:FileHandle,announced:Bool)async throws->(Process,Bool)? {
        refreshLid()
        guard replicaReady else{throw BindingIssue(syncRestriction)}
        guard canReviewLocked,let file,let worker=workerURL,let input=LockedRequest(query),
              let caller=Caller(connection),NSApp.modalWindow==nil else{
            throw BindingIssue("请先在 Cove 解锁并开启"+authName+"，或完成当前操作后重试。")
        }
        if input.alias=="kubectl",input.words.first != "kubectl" || KubeInvocation(Array(input.words.dropFirst()))==nil{
            throw BindingIssue(KubeInvocation.hint)
        }
        try LocalLink.verify(connection.fileDescriptor)
        let token=session,revision=authRevision,store=touchStore
        let panel=ReviewPanel(contentRect:.zero,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        func current()->Bool{
            guard replicaReady,session==token,currentAuth(revision),reviewPanel===panel,edgeActive,!opened,!quitWaiting,!busy,
                  !creating,!savingChanges,!mergeWriting,self.file==file,quickUnlockReady,
                  !Task.isCancelled,Caller(connection)==caller else{return false}
            return LocalLink.waiting(connection)
        }
        if !announced {
            try PipeIO.send(["wait":"caller","review":"用户  "+caller.description+"\n请求  "+input.alias+" · 参数仅在本机窗口显示\n目录  "+Caller.safe(input.cwd),
                "decision":offersPIN ? "请在 Cove 输入 PIN 并核对目标":"请在 Cove 核对命令，触碰 Touch ID 即允许这一次"],connection)
        }
        let snapshot=try await Task.detached(priority:.userInitiated){try LockedSnapshot(input,file:file)}.value
        guard canReviewLocked,session==token,self.file==file,currentAuth(revision),
              Caller(connection)==caller,LocalLink.waiting(connection),!Task.isCancelled else{throw Failure.conflict}
        edgeActive=true;pendingWindowUnlock=false;reviewPanel=panel
        var target:LockedOperation?
        var failureMessage="未批准或本次验证已取消。"
        let monitor=panel.watchPeer(connection)
        defer{
            monitor.cancel()
            target=nil
            if reviewPanel===panel{reviewPanel=nil}
            if session==token{edgeActive=false}
        }
        let scope=await panel.present(input.preview(caller,file:file),seconds:nil,menuBar:hasStatusMenu,startParked:announced,pin:reviewPIN,unlock:{state,attempt,pinPassword in
            guard current(),state.scan===attempt else{return nil}
            let context=attempt.context
            do{
                let pw:String
                if self.offersPIN{
                    guard let pinPassword else{return nil}
                    pw=pinPassword
                }else{
                    pw=try await Task.detached(priority:.userInitiated){
                        try store.load(file).unlock(file,context:context)
                    }.value
                }
                guard current(),state.scan===attempt else{return nil}
                state.loading(attempt)
                let work=Task.detached(priority:.userInitiated){
                    try LockedOperation.prepare(input,caller:caller,file:file,worker:worker,password:pw,snapshot:snapshot)
                }
                let operation=try await withTaskCancellationHandler{
                    try await work.value
                }onCancel:{work.cancel()}
                guard current(),state.scan===attempt else{return nil}
                guard !self.paused(operation.area) else{
                    operation.decline()
                    throw BindingIssue("授权中心已暂停此类调用。")
                }
                target=operation
                return operation.confirmation()
            }catch{
                if state.scan===attempt,!Task.isCancelled {
                    let reason=(error as? BindingIssue)?.message
                    failureMessage=reason ?? "无法解锁本次请求或核对授权记录。请在 Cove 检查本机验证设置和密码库。"
                }
                return nil
            }
        },resetTarget:{
            target?.decline()
            target=nil
        })
        guard scope == .once,let operation=target else{
            target?.decline()
            throw BindingIssue(panel.unavailable ? "Touch ID 不可用，请在 Cove 中解锁。":failureMessage)
        }
        let proc=try operation.deliver(connection){
            current() && !self.paused(operation.area) && (try? LocalLink.verify(connection.fileDescriptor)) != nil
        }
        if let proc{return (proc,operation.op=="agent")}
        return nil
    }
}

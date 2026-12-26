import Foundation
import CryptoKit

extension Library {
    private func finishLoadingApprovals(){
        loadingApprovals=false
        let pending=approvalWaiters;approvalWaiters.removeAll()
        pending.forEach{$0.resume()}
    }
    func clearApprovalSession(){
        approvalDisk?.finish();approvalDisk=nil;pendingRevocation=nil;finishLoadingApprovals()
        centerEditID=nil;managingApprovals=false;approvals=ApprovalBook();approvalsLoaded=false;approvalError=""
    }
    func loadApprovals()async{
        guard opened,let file,!approvalsLoaded,let worker=workerURL else{return}
        if loadingApprovals{
            await withCheckedContinuation{approvalWaiters.append($0)}
            return
        }
        loadingApprovals=true
        let token=session,pw=password
        defer{if token==session && self.file==file{finishLoadingApprovals()}}
        do{
            let (disk,book)=try await Task.detached(priority:.userInitiated){()->(ApprovalDisk,ApprovalBook) in
                let disk=ApprovalDisk(file)
                let book=try disk.load(password:pw,worker:worker)
                return (disk,book)
            }.value
            guard token==session,self.file==file,opened else{disk.finish();return}
            approvalDisk=disk;approvals=book;approvalsLoaded=true
            if disk.needsRecovery{
                approvalError="上次授权会话未正常完成。已隔离本库的长期授权，清除后需重新审批。审计记录可保留。"
                return
            }
            reconcileApprovals(rows)
        }catch{
            guard token==session,self.file==file,opened else{return}
            approvalsLoaded=true
            approvalError="无法打开本地授权库，自动批准和操作审计已暂停。若主密码已变更，可重置本机授权和记录。"
        }
    }
    func reconcileApprovals(_ saved:[Row]){
        guard approvalsLoaded,opened,approvalError.isEmpty else{return}
        var current=approvals;current.prune(saved)
        if current.grants.count != approvals.grants.count{storeApprovals(current,revoking:true)}
    }
    @discardableResult func storeApprovals(_ next:ApprovalBook,revoking:Bool=false)->Bool{
        guard opened,approvalsLoaded,approvalError.isEmpty else{return false}
        return commitApprovals(next,revoking:revoking)
    }
    private func commitApprovals(_ next:ApprovalBook,revoking:Bool)->Bool{
        do{
            guard let approvalDisk else{throw Failure.verify}
            try approvalDisk.save(next)
            approvals=next
            pendingRevocation=nil
            approvalError=""
            return true
        }catch{
            // Leave the published book at the last verified state. Never retry
            // a failed grant addition as a side effect of a later action.
            pendingRevocation=revoking ? next:nil
            approvalError=revoking ? "撤销未能确认，自动批准已暂停。请检查磁盘空间和权限后重试撤销。":"本机记录未能写入或验证，自动批准已暂停。请检查磁盘空间和权限。"
            return false
        }
    }
    func retryRevocation(){
        guard opened,approvalsLoaded,!loadingApprovals,let next=pendingRevocation else{return}
        if commitApprovals(next,revoking:true){
            reconcileApprovals(rows)
            if approvalError.isEmpty{message("已撤销并核对本机授权。")}
        }
    }
    func discardInterruptedGrants(){
        guard opened,approvalsLoaded,!loadingApprovals,let disk=approvalDisk,disk.needsRecovery else{return}
        var next=approvals
        next.record("本机授权","清除异常中断的长期授权","Cove","",area:.control,result:.revoked)
        do{
            try disk.discardInterruptedGrants(next)
            approvals=next
            approvalError=""
            message("已清除隔离授权。下次调用需重新审批。")
        }catch{approvalError="清除未能确认，自动批准仍已暂停。请检查磁盘空间和权限后重试。"}
    }
    func audit(_ area:AccessArea,_ result:AuditResult,_ action:String,rowID:String?=nil,label:String="",source:String="Cove",command:CommandSummary?=nil,token:UUID){
        guard opened,session==token,approvalsLoaded,approvalError.isEmpty else{return}
        var next=approvals
        next.record(label,action,source,"",area:area,result:result,rowID:rowID,command:command)
        storeApprovals(next)
    }
    @discardableResult func revoke(id:UUID?=nil,temporaryOnly:Bool=false,source:String="Cove")->Int{
        guard opened,approvalsLoaded,approvalError.isEmpty else{return 0}
        var next=approvals
        let count=next.revoke(id:id,temporaryOnly:temporaryOnly,source:source)
        if count>0 && !storeApprovals(next,revoking:true){return 0}
        return count
    }
    // These switches only restrict operations. Re-enabling preserves all
    // existing matching, caller validation and biometric requirements.
    private var pauseKey:String?{file.map{"paused."+TouchRecord.binding($0).base64EncodedString()}}
    func paused(_ area:AccessArea)->Bool{
        guard let key=pauseKey else{return false}
        return UserDefaults.standard.stringArray(forKey:key)?.contains(area.rawValue)==true
    }
    func setPaused(_ area:AccessArea,_ value:Bool){
        guard area != .control,opened,managingApprovals,let key=pauseKey,!edgeActive,!busy else{return}
        var disabled=Set(UserDefaults.standard.stringArray(forKey:key) ?? [])
        if value{disabled.insert(area.rawValue)}else{disabled.remove(area.rawValue)}
        if disabled.isEmpty{UserDefaults.standard.removeObject(forKey:key)}else{UserDefaults.standard.set(disabled.sorted(),forKey:key)}
        popupChoices.removeAll();objectWillChange.send()
        audit(.control,.done,value ? "已暂停":"已恢复",label:area.rawValue,token:session)
    }
    func resetApprovals(){
        guard opened,let file,!loadingApprovals else{return}
        do{
            try (approvalDisk ?? ApprovalDisk(file)).reset()
            clearApprovalSession()
            message("已清除本机授权和审批记录。下次调用需重新审批。")
        }catch{approvalError="清除失败，自动批准已停用。请检查本机文件权限。"}
    }
}

extension Caller {
    var auditSource:String{
        let names=chain.prefix(5).map{Self.safe($0.summary)}.joined(separator:" ← ")
        return "cove · "+(names.isEmpty ? "父进程不可见":names)
    }
}

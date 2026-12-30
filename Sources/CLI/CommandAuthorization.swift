import AppKit
import CryptoKit
import Security

// Retain only the session marker across an automatic lock. The previous
// authorization frame, including all decrypted data, must return first.
@MainActor private final class IdleTransfer {
    var session:UUID?
}

extension Library {
    func useTool(_ query:Msg,connection:FileHandle?=nil)async {
        if !opened,let connection {
            await lockedTool(query,connection:connection)
            return
        }
        let transfer=IdleTransfer(),peer=connection.flatMap(Caller.init),original=file
        await openedTool(query,connection:connection,transfer:transfer)
        guard let token=transfer.session,let connection else{return}
        guard session==token,!opened,file==original,let peer,Caller(connection)==peer,
              LocalLink.waiting(connection),!Task.isCancelled else{
            try? PipeIO.send(["error":"调用已结束或密码库状态已变化。"],connection)
            return
        }
        await lockedTool(query,connection:connection,announced:true)
    }

    private func openedTool(_ query:Msg,connection:FileHandle?,transfer:IdleTransfer)async {
        func respond(_ s:String,_ success:Bool=false){
            if let connection{try? PipeIO.send([success ? "status":"error":s],connection)}
            if opened {message(s)}
        }
        guard replicaReady else{return respond(syncRestriction)}
        guard opened,!managingApprovals,!managingBackups,!edgeActive,!savingChanges,!busy,!stale,!quitWaiting,draft==nil,!addingGroup,let file,let bytes,
              let alias=query["alias"],ToolRule.validAlias(alias),let op=query["action"],["run","agent","exec"].contains(op) else{return respond("请先解锁 Cove 并完成当前操作。")}
        let command=ExecCommand(request:query)
        let stored:Row
        do{stored=try KubeProfile.select(rows,alias:alias,words:command?.argv ?? [])}
        catch let reason as BindingIssue{
            if alias=="kubectl",let connection,let peer=Caller(connection){
                let token=session
                await loadApprovals()
                audit(.command,.blocked,"Kubernetes 命令或上下文校验未通过",label:alias,source:peer.auditSource,token:token)
            }
            return respond(reason.message)
        }
        catch{return respond("未找到凭据。")}
        guard !stored.credentialExpired,let configured=stored.tool else{return respond("凭据已过期、尚未生效或未授权。")}
        let token=session
        let caller=connection.flatMap(Caller.init)
        if connection != nil && caller==nil{return respond("无法核验调用来源。")}
        await loadApprovals()
        guard session==token,opened,self.file==file,approvalsLoaded,!busy,!savingChanges,!stale,!managingApprovals,!managingBackups,!edgeActive,!quitWaiting,draft==nil,!addingGroup,self.bytes==bytes else{return respond("密码库已锁定或变更。")}
        guard connection.flatMap(Caller.init)==caller,rows.contains(stored) else{return respond("调用状态已变化。")}
        let area:AccessArea=op=="agent" ? .agent:.command
        let source=caller?.auditSource ?? "Cove"
        let args=command.map{Array($0.argv.dropFirst())} ?? []
        let summary=CommandSummary(op:op,rule:configured,args:args)
        var logged=false,blockedReason="校验未通过"
        defer{
            if !logged{audit(area,.blocked,blockedReason,rowID:stored.id,label:alias,source:source,command:summary,token:token)}
        }
        if paused(area){blockedReason="本机已暂停";return respond("授权中心已暂停此类调用。")}
        let agent=ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        let cwd=query["cwd"] ?? ""
        let binding:CommandBinding
        do{
            binding=try CommandBinding(stored,others:rows,op:op,command:command,cwd:cwd,agent:agent,
                                       requestedAgent:query["agent"],remote:connection != nil)
        }catch let reason as BindingIssue {
            if reason.message==CommandAccess.deny.label{blockedReason=reason.message}
            return respond(reason.message)
        }catch{return respond("授权校验失败。")}
        let row=binding.row,rule=binding.rule,access=binding.access
        if op != "agent" && (!approvalError.isEmpty || approvalDisk==nil){
            return respond("本机审批记录不可写，已停止交付凭据。")
        }
        let paths=caller?.chain.map{$0.path} ?? []
        func candidate()->ApprovalEntry?{
            guard op != "agent",access == .remember,approvalError.isEmpty,approvalsLoaded,!paths.isEmpty else{return nil}
            return try? ApprovalEntry(row:stored,rule:rule,op:op,args:args,paths:paths,scope:.once)
        }
        let request=candidate()
        let existing=approvals.match(request)
        let matchedID=existing==nil ? nil:approvals.active.first{$0.target==request?.target}?.id
        var preparedID:UUID?
        func log(_ result:String,_ status:AuditResult = .allowed,remember:ApprovalScope = .once){
            guard session==token,opened else{return}
            logged=true
            var next=approvals
            if let preparedID{next.events.removeAll{$0.id==preparedID}}
            if let request,remember != .once{next.remember(request.granting(remember))}
            next.record(alias,result,source,op=="agent" ? "":rule.project,area:area,result:status,rowID:stored.id,
                        grantID:remember == .once ? matchedID:request?.id,program:op=="agent" ? nil:rule.program,digest:op=="agent" ? nil:rule.digest,command:summary)
            storeApprovals(next)
        }
        let review=caller?.review(summary,op:op,rule:rule) ?? "来源  Cove 应用内操作"
        let decision=existing.map{"匹配授权 · "+$0.rawValue} ?? ("请核对命令，用 "+authName+" 批准本次调用")
        if let connection {
            do{try PipeIO.send(["review":review+(op=="agent" ? "":"\n目录  "+Caller.safe(rule.project)),"decision":decision,"wait":existing==nil ? "caller":"bounded"],connection)}catch{return}
        }
        edgeActive=true
        var ownsApproval=true
        defer{if ownsApproval && session==token{edgeActive=false;edgeContext?.invalidate();edgeContext=nil;edgeDialog=nil}}
        var choice=ApprovalScope.once
        if existing==nil {
            guard (try? Store.readForAccess(file))==bytes else{return respond("密码库已变更，请重新发起。")}
            let data=TouchRequest.command(command,op:op,rule:rule,caller:caller,shortcut:query["shortcut"] ?? "no",
                row:row,file:file,remember:request != nil,error:approvalError,kube:binding.kube)
            guard let answer=await reviewWithTouch(data,connection:connection,restartAfterIdleLock:{transfer.session=$0}),
                  answer == .once || (request != nil && data.canRemember) else{
                if transfer.session != nil{return}
                if session==token{log("未批准或本机验证已取消",.denied)}
                return respond("未批准、本机验证已取消或请求已超时。")
            }
            choice=answer
        }
        guard replicaReady,session==token,opened,!stale,!busy,!savingChanges,!quitWaiting,!managingApprovals,
              draft==nil,!addingGroup,self.file==file,self.bytes==bytes,!stored.credentialExpired,(try? Store.readForAccess(file))==bytes,
              rows.first(where:{$0.id==stored.id})==stored,
              connection.flatMap(Caller.init)==caller,connection.map(LocalLink.waiting) ?? true,
              request?.target==candidate()?.target,!paused(area),
              existing==nil || (approvalError.isEmpty && approvals.match(request)==existing),
              op=="agent" || (try? configured.resolved(cwd))==rule else{return respond("调用状态已变化，请重新发起。")}
        let outcome=existing.map{"自动批准 · "+$0.rawValue} ?? "已批准 · "+choice.rawValue
        // Persist intent before any handoff. Only a successful handoff may create
        // a remembered grant. Replace the pending event after the handoff.
        if op != "agent"{
            var intent=approvals
            intent.record(alias,"已核准 · 待执行",source,rule.project,area:area,result:.allowed,rowID:stored.id,
                          grantID:matchedID,program:rule.program,digest:rule.digest,command:summary)
            guard storeApprovals(intent) else{return respond("审计写入或核对失败，未交付凭据。")}
            preparedID=intent.events.first?.id
            guard connection.flatMap(Caller.init)==caller,!stored.credentialExpired,
                  (try? Store.readForAccess(file))==bytes else{log("交付前调用状态已变化",.blocked);return respond("调用状态已变化。")}
        }
        if let command,let connection {
            do{
                var grant=try ExecGrant(command,row,rule,cwd:cwd)
                try grant.deliver(to:connection,kube:binding.kube)
                recordUse(stored.id,issued:true)
                log(outcome,remember:choice)
                message(approvalError.isEmpty ? outcome+" · "+alias:approvalError)
            }catch{log("凭据交付失败",.failed);respond("程序、凭据或授权状态已变化，或请求过大。")}
            return
        }
        let task=Task.detached{(try? Tools.launch(row,rule,agent:agent,cwd:cwd))==true}
        log(outcome,remember:choice)
        ownsApproval=false;edgeActive=false
        let ok=await task.value
        if ok && opened && session==token{
            if op=="agent"{noteAgent(row)}
            recordUse(stored.id,issued:op != "agent")
        }
        log(ok ? (op=="agent" ? "已加载 · 5 分钟":"程序正常退出"):"程序执行或加载失败",ok ? .done:.failed)
        respond(ok ? op=="agent" ? "已加入 ssh-agent · 5 分钟":"已完成授权程序" : "执行失败，请检查绑定程序、私钥或代理。",ok)
    }
}

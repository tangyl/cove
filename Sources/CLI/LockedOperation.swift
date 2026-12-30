import Foundation
import CryptoKit

// Capture only digests while the database is locked. Never approve a changed
// default context or credential mapping because an iCloud update arrived.
struct LockedSnapshot:Equatable {
    let vault:SHA256.Digest
    let manifest:Data?
    init(_ input:LockedRequest,file:URL)throws{
        vault=SHA256.hash(data:try Store.readForAccess(file))
        if input.alias=="kubectl",let path=KubeInvocation(Array(input.words.dropFirst()))?.manifest{
            guard let data=try? KubePlan.manifest(path,cwd:input.cwd) else{
                throw BindingIssue("apply 仅支持单个本地普通文件，最大 15 KiB。")
            }
            manifest=Data(SHA256.hash(data:data))
        }else{manifest=nil}
    }
}

// A short-lived, read-only vault snapshot. Only the selected row, encrypted
// file bytes and local audit session survive preparation. Nothing is installed
// into Library, and no remembered grant is matched, created or renewed.
final class LockedOperation {
    let input:LockedRequest,caller:Caller
    let file:URL,bytes:Data
    let op:String,command:ExecCommand?,binding:CommandBinding
    let disk:ApprovalDisk
    private var journal:ApprovalBook
    private var pending:UUID?
    private var consumed=false
    var area:AccessArea{op=="agent" ? .agent:.command}
    var rule:ToolRule{binding.rule}
    var row:Row{binding.row}

    private init(_ input:LockedRequest,caller:Caller,file:URL,bytes:Data,op:String,command:ExecCommand?,
                 binding:CommandBinding,disk:ApprovalDisk,journal:ApprovalBook){
        self.input=input;self.caller=caller;self.file=file;self.bytes=bytes
        self.op=op;self.command=command;self.binding=binding;self.disk=disk;self.journal=journal
    }
    deinit {disk.finish()}

    static func prepare(_ input:LockedRequest,caller:Caller,file:URL,worker:URL,password:String,snapshot:LockedSnapshot)throws->LockedOperation{
        let bytes=try Store.readForAccess(file)
        guard SHA256.hash(data:bytes)==snapshot.vault else{throw BindingIssue("审批期间密码库已更新，本次未执行。")}
        let rows=try Store.run(Request(op:"open",password:password,blob:bytes),worker:worker).rows
        try Task.checkCancellation()
        let stored=try KubeProfile.select(rows,alias:input.alias,words:input.words)
        guard let configured=stored.tool else{
            throw BindingIssue("没有唯一、有效的授权。")
        }
        let (op,command)=try input.resolve(stored)
        let disk=ApprovalDisk(file)
        var transferred=false
        defer{if !transferred{disk.finish()}}
        var journal=try disk.load(password:password,worker:worker)
        guard !disk.needsRecovery else{throw BindingIssue("请先在授权中心检查中断的授权记录。")}
        try Task.checkCancellation()
        let binding:CommandBinding
        do{
            binding=try CommandBinding(stored,others:rows,op:op,command:command,cwd:input.cwd,
                agent:ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"],requestedAgent:input.agent,remote:true)
            guard binding.kube?.manifestHash==snapshot.manifest,try Store.readForAccess(file)==bytes else{throw Failure.conflict}
        }catch{
            let summary=CommandSummary(op:op,rule:configured,args:command.map{Array($0.argv.dropFirst())} ?? [])
            journal.record(input.alias,"锁定时校验未通过",caller.auditSource,"",area:op=="agent" ? .agent:.command,
                           result:.blocked,rowID:stored.id,command:summary)
            try disk.save(journal)
            throw error
        }
        transferred=true
        return LockedOperation(input,caller:caller,file:file,bytes:bytes,op:op,command:command,
                               binding:binding,disk:disk,journal:journal)
    }

    func confirmation()->TouchRequest {
        let details=TouchRequest.command(command,op:op,rule:rule,caller:caller,shortcut:input.shortcut,
                                         row:row,file:file,remember:false,error:"",kube:binding.kube)
        if row.isKube{return details}
        let api=row.api
        let account=op=="agent" || api.account.isEmpty ? row.label:api.account+" · "+row.label
        let destination:String
        if op=="agent"{destination="本机 ssh-agent · 5 分钟"}
        else if let host=api.configuredGitHost{destination=host}
        else{
            let settings=api.items(row).filter{$0.visibleSetting}.map{$0.review}
            destination=([api.serviceName,api.region]+settings).filter{!$0.isEmpty}.joined(separator:" · ")
        }
        let fields=[TouchRequest.Field("person.crop.circle","账号 / 条目",Caller.safe(account)),
                    TouchRequest.Field("scope","配置目标",Caller.safe(destination))]
        return TouchRequest(title:"核对本次授权",symbol:details.symbol,subject:details.subject,
            badge:details.badge,command:input.commandLine,fields:fields+details.fields,extra:details.extra,
            notice:details.notice+" 主窗口保持锁定。")
    }

    private func record(_ action:String,_ result:AuditResult)throws{
        var next=journal
        if let pending{next.events.removeAll{$0.id==pending}}
        let summary=CommandSummary(op:op,rule:rule,args:command.map{Array($0.argv.dropFirst())} ?? [])
        next.record(input.alias,action,caller.auditSource,op=="agent" ? "":rule.project,
                    area:area,result:result,rowID:row.id,program:op=="agent" ? nil:rule.program,
                    digest:op=="agent" ? nil:rule.digest,command:summary)
        try disk.save(next)
        journal=next
    }
    func decline(){
        guard !consumed else{return}
        consumed=true
        try? record("锁定时未批准",.denied)
    }
    // Never hand a credential to the CLI before the journal write and readback.
    // The caller supplies the same peer, vault, session and pause checks twice.
    func deliver(_ socket:FileHandle,valid:()->Bool)throws->Process? {
        guard !consumed else{throw Failure.invalid}
        consumed=true
        do{
            guard valid(),!row.credentialExpired,try Store.readForAccess(file)==bytes,
                  op=="agent" || (try? rule.resolved(input.cwd))==rule else{throw Failure.conflict}
            try record("锁定时核准 · 待交付",.allowed)
            pending=journal.events.first?.id
            guard valid(),!row.credentialExpired,try Store.readForAccess(file)==bytes else{throw Failure.conflict}
            if let command {
                var grant=try ExecGrant(command,row,rule,cwd:input.cwd)
                try grant.deliver(to:socket,kube:binding.kube)
                try? record("锁定时已批准 · 仅这一次",.allowed)
                return nil
            }
            let process=try Tools.start(row,rule,agent:input.agent,cwd:input.cwd)
            try? record("锁定时已启动 · 仅这一次",.allowed)
            return process
        }catch{
            try? record("锁定时未能交付",.failed)
            throw error
        }
    }
}

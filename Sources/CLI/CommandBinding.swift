import Foundation

// Shared by an unlocked session and a single locked-window request.
struct BindingIssue:Error {
    let message:String
    init(_ message:String){self.message=message}
}

struct CommandBinding {
    let row:Row,rule:ToolRule,access:CommandAccess
    var kube:KubePlan?
    init(_ stored:Row,others:[Row],op:String,command:ExecCommand?,cwd:String,agent:String?,
         requestedAgent:String?,remote:Bool)throws {
        guard !stored.bin,!stored.credentialExpired,let configured=stored.tool,
              (stored.isKube ? op=="exec":stored.kind==(op=="agent" ? "SSH 密钥":"API Key")) else{throw BindingIssue("没有唯一、有效的授权。")}
        if op=="agent" && (agent==nil || agent?.isEmpty==true || (remote && requestedAgent != agent)){
            throw BindingIssue("请使用与 Cove 相同的 Mac 系统 ssh-agent。")
        }
        var resolved=stored
        if op != "agent" {
            guard configured.automaticAliyun != true else{throw BindingIssue("请先在 Cove 编辑这条授权，核对 aliyun 路径并保存以绑定指纹。")}
            guard let current=try? configured.resolved(cwd) else{
                throw BindingIssue("授权程序缺失、路径或指纹变化，或签名无效。已阻止调用，请核实来源后重新绑定。")
            }
            resolved.tool=current
        }
        guard let bound=resolved.tool else{throw Failure.invalid}
        if let issue=bound.issue(resolved,others:others,cwd:cwd){throw BindingIssue(issue)}
        let args=command.map{Array($0.argv.dropFirst())} ?? []
        let policy:CommandAccess=op=="agent" ? .once:CommandParsers.access(bound,op:op,args:args,host:resolved.api.configuredGitHost)
        guard policy != .deny else{throw BindingIssue(CommandAccess.deny.label)}
        if op=="exec" {
            guard let command,remote else{throw BindingIssue("命令参数不完整。")}
            if let problem=command.issue(resolved,bound){throw BindingIssue(problem)}
        }else if command != nil || !["run","agent"].contains(op){throw Failure.invalid}
        if op != "agent",let git=resolved.api.recognizedGit,git.command != CommandParsers.lookup(bound.program)?.executable {
            throw BindingIssue("绑定程序与凭据类型不匹配")
        }
        if resolved.isKube{
            kube=try KubePlan(row:resolved,rule:bound,args:args,others:others)
        }
        row=resolved;rule=bound;access=resolved.kube?.eks==nil ? policy:.once
    }
}

import Foundation

// Help must work offline, including when the vault is locked. Do not enumerate
// bindings or include any values from the vault in agent instructions.
enum ToolGuide {
    static let wait="等待本人审批 · 请保持原进程运行，直到批准或拒绝。不要重复发起或改用原 CLI。"
    static let examples="""
      gh repo list                    →  cove gh repo list
      glab mr list                    →  cove glab mr list
      aws sts get-caller-identity      →  cove aws sts get-caller-identity
      aliyun sts GetCallerIdentity     →  cove aliyun sts GetCallerIdentity
      kubectl get pods                →  cove kubectl get pods
    """
    static let usage="""
    Cove 接管命令行密钥 · 用 cove <别名> 替代原 CLI 名称，后面的子命令和参数照常写。
    请保持 Mac 上的 Cove 运行，先在凭据中绑定已安装的 CLI 并开启参数调用。
    以别名和程序同名为例
    \(examples)
    别名不同时，例如 gh 绑定为 work-gh，使用 cove work-gh repo list。
    Cove 在授权通过后向绑定程序提供凭据，保留终端输入、输出和退出码。无需另行登录或手填 Token。
    有待审批提示时，请等待本人在 Mac 上批准或拒绝，保持进程运行，不要超时重试。
    已记住且精确匹配的授权可直接执行。Cove 会拦截导出凭据等操作，kubectl 有独立的命令限制。
    """
    static let agent="""
    请用 Cove 接管密钥的命令替代直接调用原 CLI。保留原有子命令和参数，使用我配置的别名。
    \(examples)
    以上示例假设别名同名。Cove 会为获准的调用提供凭据。不要索取、读取或打印密钥，也不要另行登录。
    看到「等待本人审批」时，告诉我正在等审批，保持原进程运行，轮询同一个任务直到命令结束。
    不要设置短超时、重复执行或改用原 CLI。若我拒绝、调用中断或策略拦截，停下并报告结果。
    仅使用支持的操作。kubectl 的限制见 cove kubectl --help。
    """
    static let exec="""
    cove exec <别名> -- <绑定程序> [参数…]
    例如 cove exec work-gh -- gh repo list，与 cove work-gh repo list 等效。
    """
    static func localHelp(_ words:[String])->String?{
        if words.isEmpty || words==["--help"] || words==["-h"] || words==["help"] {return Tools.help}
        if words==["--guide"] || words==["help","tools"] {return agent}
        if words==["exec","--help"] || words==["help","exec"] {return exec+"\n\n"+usage}
        if words.count==2,["help","--help"].contains(words[0]),["gh","glab","aws","aliyun"].contains(words[1]){
            return usage+"\n\n原生参数帮助可用 "+words[1]+" --help 查看。"
        }
        return nil
    }
}

extension ToolRule {
    var cliExampleSuffix:String{
        guard allowExec==true else{return ""}
        let name=automaticAliyun==true ? "aliyun":URL(fileURLWithPath:program).lastPathComponent
        switch name{
        case "gh","glab":return " repo list"
        case "aws":return " sts get-caller-identity"
        case "aliyun":return " sts GetCallerIdentity"
        default:return ""
        }
    }
}

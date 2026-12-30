import Foundation

struct CredentialField:Codable,Equatable {
    var name="",value=""
    // Missing on existing fields, which must remain secret.
    var configuration:Bool?
    var visibleSetting:Bool {configuration==true && settingName}
    var settingName:Bool {
        let pattern="^[A-Z][A-Z0-9_]{0,63}_(HOST|PORT|URL|ENDPOINT|REGION|PROJECT|NAMESPACE|MODEL|VERSION)$"
        return name.range(of:pattern,options:.regularExpression)==name.startIndex..<name.endIndex
    }
    var validForCLI:Bool{
        let n=name
        let pattern="^[A-Z][A-Z0-9_]{0,63}_(KEY|TOKEN|SECRET|PASSWORD|ID|AK|SK)$"
        return (settingName || n.range(of:pattern,options:.regularExpression)==n.startIndex..<n.endIndex) &&
              !["DYLD_","LD_","BASH_","ZSH_","SSH_","GIT_","PYTHON","NODE_","RUBY","PERL"].contains(where:{n.hasPrefix($0)})
    }
    var review:String {visibleSetting ? name+" = "+value:name}
}
struct Credential:Codable,Equatable {
    var provider="单密钥",environment="未分类",account="",region=""
    var identifier="",token=""
    var fields=[CredentialField]()
    var expires:Int?,rotate:Int?
    static let providers=["单密钥","GitLab","GitHub","阿里云","腾讯云","AWS","华为云","OAuth","自定义"]
    static let environments=["未分类","生产环境","测试环境","开发环境","个人"]
    var single:Bool{provider=="单密钥"}
    var custom:Bool{provider=="自定义" || git != nil}
    var git:GitService?{GitService(rawValue:provider)}
    var recognizedGit:GitService?{
        if let git{return git}
        guard provider=="自定义",fields.count==2 else{return nil}
        return GitService.allCases.first{service in
            guard let host=fields.first(where:{$0.name==service.hostKey && $0.visibleSetting}) else{return false}
            return fields.contains{$0.name==service.tokenKey(host.value) && !$0.visibleSetting}
        }
    }
    var configuredGitHost:String?{
        guard let service=recognizedGit else{return nil}
        return fields.first{$0.visibleSetting && $0.name==service.hostKey}?.value
    }
    var serviceName:String{recognizedGit?.rawValue ?? provider}
    var pair:Bool{!single && !custom}
    var cloud:Bool{pair && provider != "OAuth"}
    var labels:[String]{
        switch provider{
        case "腾讯云":return ["SecretId","SecretKey"]
        case "华为云":return ["AK","SK"]
        case "OAuth":return ["Client ID","Client Secret"]
        case "AWS":return ["Access Key ID","Secret Access Key"]
        default:return ["AccessKey ID","AccessKey Secret"]
        }
    }
    // Only fixed templates can supply region settings. Custom names are checked separately.
    var names:[String]{
        switch provider{
        case "阿里云":return ["ALIBABA_CLOUD_ACCESS_KEY_ID","ALIBABA_CLOUD_ACCESS_KEY_SECRET","ALIBABA_CLOUD_SECURITY_TOKEN","ALIBABA_CLOUD_REGION_ID"]
        case "腾讯云":return ["TENCENTCLOUD_SECRET_ID","TENCENTCLOUD_SECRET_KEY","TENCENTCLOUD_TOKEN","TENCENTCLOUD_REGION"]
        case "AWS":return ["AWS_ACCESS_KEY_ID","AWS_SECRET_ACCESS_KEY","AWS_SESSION_TOKEN","AWS_REGION"]
        case "华为云":return ["HUAWEICLOUD_SDK_AK","HUAWEICLOUD_SDK_SK","HUAWEICLOUD_SDK_SECURITY_TOKEN"]
        case "OAuth":return ["CLIENT_ID","CLIENT_SECRET"]
        default:return []
        }
    }
    var onlySecret:CredentialField? {
        let secrets=fields.filter{!$0.visibleSetting}
        return custom && secrets.count==1 && !secrets[0].value.isEmpty ? secrets[0]:nil
    }
    var searchTerms:[String]{[provider,serviceName,recognizedGit?.command ?? "",environment,account,region]+fields.map{$0.name}}
    func items(_ row:Row)->[CredentialField]{
        if single{return [CredentialField(name:row.user,value:row.secret)]+fields}
        if custom{return fields}
        return zip(names,[identifier,row.secret,token,region]).compactMap{key,value in
            value.isEmpty ? nil:CredentialField(name:key,value:value)
        }
    }
    func issue(_ row:Row,forRun:Bool)->String?{
        guard Self.providers.contains(provider) else{return "未知凭据模板，请检查原记录。"}
        let valid:(String)->Bool={value in
            !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !value.utf8.contains(0) && !value.uppercased().contains("{REF:")
        }
        if let git {
            guard fields.count==2,fields[1].name==git.hostKey,fields[1].visibleSetting,
                  fields[0].name==git.tokenKey(fields[1].value),fields[0].configuration != true,
                  GitService.validHost(fields[1].value) else{return "请填写有效主机名，例如 git.example.com，不要包含协议、端口、路径或泛域名。"}
            guard valid(fields[0].value),!fields[0].value.contains(where:{$0.isWhitespace}) else{return "请填写不含空格或换行的 Token。"}
        }
        if pair && (!valid(identifier) || !valid(row.secret)){return "请填写完整的一对凭据。"}
        if !token.isEmpty && (!cloud || !valid(token) || expires==nil){return "临时令牌需要设置准确的到期时间。"}
        if single && !fields.isEmpty || custom {
            let all=items(row)
            guard Set(all.map{$0.name.lowercased()}).count==all.count else{return "环境变量名不能重复。"}
            for f in fields where f.configuration==true || (forRun && f.settingName) {
                guard f.settingName else{return "普通配置请使用大写变量名，如 SERVICE_HOST、SERVICE_URL 或 SERVICE_REGION。密钥请单独添加。"}
                guard valid(f.value),f.value.utf8.count<=2048,f.value.rangeOfCharacter(from:.controlCharacters)==nil else{return "请填写单行配置值，最长 2048 字节。"}
            }
            guard !fields.isEmpty,Set(fields.map{$0.name.lowercased()}).count==fields.count,
                  fields.allSatisfy({valid($0.name) && $0.name.count<=100 && !$0.name.contains("\n") && valid($0.value)}) else{return "请填写完整的字段名和值，字段名不能重复。"}
        }
        guard forRun else{return nil}
        if row.credentialExpired{return "凭据已过期，已停止命令行授权。"}
        for field in items(row){
            guard valid(field.value),field.value.utf8.count<=65536 else{return "请检查凭据值，不能包含引用、空值或过长内容。"}
            if single || custom{
                guard field.validForCLI else{return "命令行变量须为大写凭据名称，如 SERVICE_KEY、SERVICE_TOKEN，普通配置请用「添加配置变量」。不能注入系统控制变量。"}
            }
        }
        return nil
    }
    func reminder(at now:Date=Date())->String?{
        let time=Int(now.timeIntervalSince1970)
        if let expires,expires<=time{return "已过期"}
        if let expires,expires<=time+86400{return "24 小时内到期"}
        if let rotate,rotate<=time{return "请轮换密钥"}
        if let expires,expires<=time+604800{return "7 天内到期"}
        if let rotate,rotate<=time+604800{return "7 天内轮换"}
        return nil
    }
}
extension Row{
    var api:Credential {credential ?? Credential()}
    var credentialExpired:Bool{
        if isKube{return expired || kube?.unavailable != false}
        if kind=="API Key",let end=credential?.expires{return end<=Int(Date().timeIntervalSince1970)}
        return expired
    }
    var credentialWarning:String?{
        if isKube,!bin{return kube==nil ? "配置损坏":kube?.warning}
        guard kind=="API Key",!bin else{return nil}
        return credentialExpired ? "已过期":credential?.reminder()
    }
}

enum GitService:String,CaseIterable {
    case gitlab="GitLab",github="GitHub"
    var command:String{self == .gitlab ? "glab":"gh"}
    var hostKey:String{self == .gitlab ? "GITLAB_HOST":"GH_HOST"}
    var defaultHost:String{self == .gitlab ? "gitlab.com":"github.com"}
    func tokenKey(_ host:String)->String{
        if self == .gitlab{return "GITLAB_TOKEN"}
        let h=host.lowercased()
        return h=="github.com" || h=="github.localhost" || h.hasSuffix(".ghe.com") ? "GH_TOKEN":"GH_ENTERPRISE_TOKEN"
    }
    static func validHost(_ host:String)->Bool{
        LoginDomains.validHost(host.lowercased()) && host.utf8.allSatisfy{$0<128}
    }
    var template:[CredentialField]{
        [.init(name:tokenKey(defaultHost)),.init(name:hostKey,value:defaultHost,configuration:true)]
    }
    var rule:ToolRule{
        ToolRule(alias:command,program:ToolRule.lookup(command) ?? command,allowExec:true)
    }
}

extension LocalActivity{
    func inactiveDate(_ row:Row)->Date?{
        guard row.kind=="API Key",!row.bin else{return nil}
        let changed=ISO8601DateFormatter.fractional.date(from:row.changed) ?? since
        return max(since,issued[row.id] ?? changed).addingTimeInterval(90*86400)
    }
    func warning(_ row:Row,at now:Date=Date())->String?{
        if let warning=row.credentialWarning{return warning}
        if let date=inactiveDate(row),now>=date{return "90 天未在本机复制或调用"}
        return nil
    }
}

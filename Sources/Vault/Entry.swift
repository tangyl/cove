import AppKit

struct Row: Codable, Identifiable, Equatable {
    var id="", group="", title="", user="", secret="", url="", notes="", tags=[String](), links=[String](), star=false, otp="", kind="登录", bin=false, ref="", history=0, changed="", expired=false
    var credential:Credential?
    var tool:ToolRule? = nil
    var server:ServerInfo?
    var kubePayload:String?
    var sshPublicKey:String?
    var isolated:Bool?
    var guarded:Bool?
    var pinned:Bool?
    var loginDomains:LoginDomains?
    var directories:[String]?
    var accountID:String?
    var attachments:[FileInfo]?
    var isFile:Bool {kind=="文件"}
    var isNote:Bool {kind=="安全笔记"}
    var protectedNote:Bool {isNote && guarded==true}
    var isServer:Bool {kind=="服务器"}
    var host:String {URL(string:url)?.host ?? ""}
    var label:String {title.isEmpty ? (host.isEmpty ? "未命名":host):title}
    var linked:Bool {loginDomains != nil || !links.isEmpty || !ref.isEmpty || tags.contains("LDAP")}
    var search:String {
        var fields=[title,user,url,kind]+tags+links
        if let d=loginDomains{fields += ["泛域名"]+d.include+d.exclude}
        if let k=kube{fields += [k.context,k.cluster,k.identity,k.namespace,k.server,k.method]}
        if kind=="API Key"{fields += api.searchTerms}
        if isFile && guarded != true {fields += (attachments ?? []).map{$0.name}}
        if isNote && !protectedNote {fields.append(notes)}
        if let s=server,isServer {fields += [s.address,s.transport,s.environment,String(s.port)]}
        return fields.joined(separator:" ")
    }
}
struct Folder: Codable, Identifiable {let id,name:String}

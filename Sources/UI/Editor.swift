import SwiftUI

struct GroupForm:View {
    @ObservedObject var m:Library
    @State var name=""
    var body:some View{
        VStack(alignment:.leading,spacing:15){
            Text("新建分组").font(.title2.bold())
            Text("上级分组 · "+(m.groups.first{$0.id==m.scope}?.name ?? m.groups.first?.name ?? ""))
            TextField("例如 工作、个人",text:$name)
            if !m.problem.isEmpty {Text(m.problem).foregroundStyle(.orange)}
            HStack{
                if m.busy{ProgressView().controlSize(.small)};Spacer()
                Button("取消"){m.addingGroup=false;m.problem=""}.keyboardShortcut(.cancelAction)
                Button("创建"){m.perform("group",name:name.trimmingCharacters(in:.whitespaces))}.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in:.whitespaces).isEmpty)
            }
        }.disabled(m.busy).padding(24).frame(width:380).interactiveDismissDisabled()
    }
}
struct Editor:View {
    @ObservedObject var m:Library
    @State var row:Row
    @State private var tags=""
    @State private var urls=""
    private struct DomainField:Identifiable {
        let id=UUID()
        var value=""
    }
    @State private var domains=[DomainField()]
    @State private var excluded=""
    @State private var reveal=false
    @State private var server=ServerInfo()
    @State private var config=Credential()
    @State private var auth="密码"
    @State private var source=""
    @State private var ready=false
    var snapshot:EditorSnapshot{
        var s=EditorSnapshot(row)
        s.tags=tags;s.urls=urls;s.domains=domains.map{$0.value};s.excluded=excluded
        s.server=server;s.config=config;s.auth=auth;s.source=source
        return s
    }
    // Keep binding separate from mutating the draft (Swift 6.1 optimizer).
    @inline(never) private static func resolveProgram(_ existing:ToolRule?) throws -> ToolRule? {
        guard let rule=existing else {return nil}
        if rule.automaticAliyun == true {return try rule.bindingProgram(ToolRule.aliyunPath ?? "aliyun")}
        if rule.digest.isEmpty {return try rule.bindingProgram(rule.program)}
        return rule
    }
    func save(){
        var r=row
        r.title=r.title.trimmingCharacters(in:.whitespacesAndNewlines)
        r.tags=tags.components(separatedBy:CharacterSet(charactersIn:",，;；:")).map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}.filter{!$0.isEmpty}
        r.links=urls.split(whereSeparator:{$0.isNewline}).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty}
        r.loginDomains=nil
        if r.kind=="登录" {
            let settings=LoginDomains(include:domains.flatMap{LoginDomains.lines($0.value)},exclude:LoginDomains.lines(excluded))
            if !settings.include.isEmpty || !settings.exclude.isEmpty {
                guard settings.valid else{m.problem="请填写 *.example.com 格式的域名，排除项可填具体主机或泛域名。每行一个，不可重复或使用公共后缀。";return}
                r.loginDomains=settings
            }
            if r.url.contains("*"){m.problem="请将泛域名填写在「泛域名」中，主网址可留空。";return}
        }
        if r.kind=="API Key"{
            if !config.single {r.user=""}
            if config.custom {r.secret=""}
            if !config.pair{config.identifier=""}
            if !config.cloud {config.token="";config.region=""}
            if config.pair {config.fields=[]}
            if !config.token.isEmpty && (config.expires ?? 0)<=Int(Date().timeIntervalSince1970) && config.token != m.rows.first(where:{$0.id==r.id})?.api.token {
                m.problem="新令牌请按签发信息填写未来的到期时间。";return
            }
            if config.custom && m.creation != nil && !config.fields.contains(where:{!$0.visibleSetting && !$0.value.isEmpty}) {
                m.problem="请在 Cove 填写至少一项密钥。";return
            }
            if config.single && r.secret.isEmpty {m.problem="请填写密钥。";return}
            if let issue=config.issue(r,forRun:false){m.problem=issue;return}
            if r.title.isEmpty,let alias=r.tool?.alias{r.title=alias}
            do { r.tool = try Self.resolveProgram(r.tool) }
            catch {m.problem="找不到可执行程序或签名无效，请输入命令名或选择文件。";return}
            r.credential=config
            r.expired=config.expires.map{$0<=Int(Date().timeIntervalSince1970)} ?? false
        }else{r.credential=nil}
        if r.isServer {
            server.address=server.address.trimmingCharacters(in:.whitespacesAndNewlines)
            guard server.valid else{m.problem="请填写主机名或 IP 和 1 至 65535 的端口。";return}
            if server.terminal && (try? server.command(r.user)) == nil {m.problem="请填写有效的 SSH 用户名。";return}
            if auth=="SSH 密钥" {
                guard server.terminal,m.rows.contains(where:{$0.kind=="SSH 密钥" && $0.id==server.keyID && !$0.bin}) else{m.problem="请选择 SSH 密钥。";return}
                r.secret=""
            }else{
                server.keyID=""
                if auth=="关联账号" {
                    guard let login=m.rows.first(where:{$0.id==source && $0.kind=="登录" && !$0.bin}),BrowserPolicy.source(login,m.rows) != nil else{m.problem="请选择可用的登录账号。";return}
                    r.secret="{REF:P@I:"+source.uppercased()+"}"
                }
            }
            r.server=server
        }
        let original=m.rows.first{$0.id==row.id}
        for s in r.links where !(original?.links.contains(s) ?? false) {
            guard let u=URLComponents(string:s),u.scheme?.lowercased()=="https",u.host?.isEmpty==false,u.user==nil,u.password==nil,!s.contains("*") else {m.problem="请逐行填写完整的 HTTPS 登录网址，泛域名请填入「泛域名」。";return}
        }
        if !r.otp.isEmpty,r.otp != original?.otp,TOTP(r.otp)==nil {m.problem="请检查动态验证码密钥或 otpauth 地址。";return}
        if r.title.isEmpty {m.problem="请输入标题。";return}
        if r.links.count != Set(r.links).count {m.problem="请移除重复的关联网址。";return}
        if r.kind != "SSH 密钥" && r.kind != "API Key"{r.tool=nil}
        m.perform("edit",row:r)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            if m.draftWarning{Text("本机草稿未写入，请检查磁盘并在锁库前保存。").foregroundStyle(.orange)}
            Text(row.kind=="API Key" ? "API Key 与云凭据":row.id.isEmpty ? "新建条目":"编辑条目").font(.title2.bold())
            if m.creation != nil {
                Label("命令行请求 · "+m.creationSource+"    仅在此填写密钥，保存前请核对。",systemImage:"terminal")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            if row.isNote {NoteEditor(m:m,row:$row)}
            else {
            Form{
                TextField("标题",text:$row.title)
                Picker("类型",selection:$row.kind){ForEach((row.id.isEmpty ? ["登录","服务器","API Key","安全笔记","SSH 密钥"]:row.isFile ? ["文件"]:row.isServer ? ["服务器"]:row.kind=="API Key" ? ["API Key"]:["登录","API Key","SSH 密钥"]),id:\.self){Text($0)}}
                    .disabled(m.creation != nil || (!row.id.isEmpty && m.draft?.kind=="SSH 密钥"))
                Picker("分组",selection:$row.group){ForEach(m.groups){g in Text(g.name).tag(g.id)}}
                TextField("标签",text:$tags,prompt:Text("多个标签用逗号分隔"))
                if row.kind=="API Key" {
                    CredentialEditor(row:$row,c:$config,fromCLI:m.creation != nil)
                    ToolEditor(m:m,row:$row,provider:config.provider)
                    TextField("控制台地址",text:$row.url,prompt:Text("可选"))
                }else if row.isFile {
                    Section("文件包"){
                        Text(row.packageSummary).foregroundStyle(.secondary)
                        Picker("关联账号",selection:Binding(get:{row.accountID ?? ""},set:{row.accountID=$0.isEmpty ? nil:$0})){
                            Text("无").tag("")
                            ForEach(m.rows.filter{!$0.bin && ["登录","API Key","服务器","SSH 密钥"].contains($0.kind)}){r in
                                Text(r.label+" · "+(r.kind=="登录" || r.isServer ? m.account(r):r.kind)).tag(r.id)
                            }
                        }
                        Toggle("查看文件包时进行本机验证",isOn:Binding(get:{row.guarded==true},set:{row.guarded=$0}))
                        Text("保护范围为 Cove 内的查看操作。其他客户端解锁 KDBX 后仍可读取附件。").font(.caption).foregroundStyle(.secondary)
                    }
                }else if row.kind=="SSH 密钥" {
                    SSHKeyEditor(m:m,row:$row,reveal:$reveal)
                    TextField("用户名",text:$row.user,prompt:Text("可选"))
                    ToolEditor(m:m,row:$row)
                }else if row.isServer {
                    ServerEditor(m:m,row:$row,server:$server,auth:$auth,source:$source)
                }else{
                TextField("用户名",text:$row.user,prompt:Text("可选"))
                if row.kind != "安全笔记" || !row.secret.isEmpty {
                    LabeledContent("密码"){
                        if reveal {TextField("",text:$row.secret)}else{SecureField("",text:$row.secret)}
                        Button{reveal.toggle()}label:{Image(systemName:reveal ? "eye.slash":"eye")}
                        if row.kind=="登录" {
                            Button("生成"){let chars=Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#$%+-_");row.secret=String((0..<24).map{_ in chars.randomElement()!})}
                        }
                    }
                    if !row.ref.isEmpty {
                        Text("密码来源 · "+(m.rows.first{$0.id==row.ref}?.label ?? "无法找到")+"。替换密码会解除引用。").foregroundStyle(.orange)
                    }
                }
                TextField(row.kind=="登录" ? "网址":"地址",text:$row.url,prompt:Text("https://"))
                if row.kind=="登录" {
                    SecureField("动态验证码",text:$row.otp,prompt:Text("可选 · Base32 或 otpauth://"))
                    Section("泛域名"){
                        ForEach($domains){$field in
                            HStack {
                                TextField("匹配域名",text:$field.value,prompt:Text("*.example.com"),axis:.vertical).lineLimit(1...5)
                                Button {
                                    let removed=field.id;domains.removeAll{$0.id==removed}
                                    if domains.isEmpty {domains.append(DomainField())}
                                }label:{Image(systemName:"minus.circle")}.buttonStyle(.borderless).help("移除此泛域名")
                            }
                        }
                        Button {domains.append(DomainField())}label:{Label("添加泛域名",systemImage:"plus.circle")}
                        if domains.contains(where:{!$0.value.isEmpty}) || !excluded.isEmpty {
                            TextField("排除名单",text:$excluded,prompt:Text("test.example.com"),axis:.vertical).lineLimit(1...5)
                            Text("仅匹配 HTTPS 默认端口的各级子域名，不含根域名。排除项优先，可填主机名或 *.子域名。每次填充前请确认网站可信。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("关联系统 · 每行一个 HTTPS 网址"){
                        TextField("附加网址",text:$urls,prompt:Text("https://git.example.org"),axis:.vertical).lineLimit(2...6)
                        Text("只有共用此账号和密码的网站才能添加。关联将影响浏览器匹配。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                }
                Section("备注"){TextEditor(text:$row.notes).frame(minHeight:76)}
            }.formStyle(.grouped)
            if !m.problem.isEmpty {Text(m.problem).foregroundStyle(.orange)}
            HStack{

                if m.busy{ProgressView().controlSize(.small);Text("正在重新加密和复核…")}
                Spacer();Button("取消"){m.finishDraft();m.draft=nil;m.problem=""}.keyboardShortcut(.cancelAction)
                if m.hasCloudConflict {Text("iCloud 冲突，主库已暂停写入").font(.caption).foregroundStyle(.orange)}
                Button(m.hasCloudConflict ? "另存加密恢复副本":"保存",action:save).buttonStyle(.borderedProminent).keyboardShortcut("s")
            }
            }
        }.padding(22).frame(width:row.isNote ? 760:row.kind=="API Key" ? 680:600,height:640).disabled(m.busy).interactiveDismissDisabled()
        .onChange(of:row.kind){old,_ in
            row.tool=nil;reveal=false
            if old=="API Key" || row.kind=="API Key" {
                config=Credential();row.user="";row.secret="";row.links=[];urls="";row.url="";row.otp=""
            }
            if old=="SSH 密钥" || row.kind=="SSH 密钥" {
                row.secret="";row.sshPublicKey=nil;row.links=[];urls="";row.url="";row.otp=""
            }
            if row.isServer || row.isNote {row.secret="";row.links=[];urls="";row.url="";row.otp=""}
        }
        .onAppear{
            if let rules=row.loginDomains,!rules.include.isEmpty {domains=rules.include.map{DomainField(value:$0)}}
            excluded=row.loginDomains?.exclude.joined(separator:"\n") ?? ""
            if row.kind=="API Key"{config=row.api}
            if let data=row.server{server=data}
            if row.server?.keyID.isEmpty==false {auth="SSH 密钥"}
            else if row.isServer && !row.ref.isEmpty {auth="关联账号";source=row.ref}
            tags=row.tags.filter{$0 != "Favorite"}.joined(separator:", ");urls=row.links.joined(separator:"\n")
            if let s=m.resuming{
                tags=s.tags;urls=s.urls;domains=s.domains.map{DomainField(value:$0)};excluded=s.excluded
                config=s.config;server=s.server;auth=s.auth;source=s.source
            }
            DispatchQueue.main.async{ready=true}
        }
        .onChange(of:snapshot){_,value in
            if ready && !row.isNote{m.stageDraft(value)}
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in reveal=false}
    }
}

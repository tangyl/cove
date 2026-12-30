import SwiftUI

struct Detail:View {
    @ObservedObject var m:Library
    let r:Row
    @State private var allowed=false
    var body:some View{
        Group{
            if r.isolated==true{
                VStack(spacing:14){
                    Image(systemName:"exclamationmark.folder").font(.system(size:38)).foregroundStyle(.orange)
                    Text(r.label).font(.title2.bold())
                    Text("文件包信息异常，已隔离").font(.headline)
                    Text("原始附件保留在库中。其他条目可以继续使用。").foregroundStyle(.secondary)
                    Button("从备份查找可恢复版本"){m.managingBackups=true}.disabled(!m.canMerge)
                }
            }else if (r.protectedNote || (r.isFile && r.guarded==true)) && !allowed && !r.bin {
                VStack(spacing:16){
                    Image(systemName:"lock.doc").font(.system(size:44)).foregroundStyle(blue)
                    Text(r.label).font(.title2.bold())
                    Button("验证后查看"){
                        Task{if await m.approveAction(r.isFile ? "查看加密文件包":"查看加密笔记"),m.selected==r{allowed=true}}
                    }.buttonStyle(.borderedProminent)
                }
            }else{EntryDetails(m:m,r:r)}
        }.onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in allowed=false}
        .onChange(of:r.changed){_,_ in allowed=false}
    }
}
struct EntryDetails:View {
    @ObservedObject var m:Library
    let r:Row
    @State private var reveal=false
    @State private var showLinks=false
    private var subtitle:String{
        if r.bin{return "回收站"}
        if let k=r.kube{return (k.preferred ? "默认上下文  ·  ":"")+k.method}
        if let server=r.server{return server.transport+"  ·  "+server.environment}
        if let domains=r.loginDomains{return "泛域名  ·  "+domains.include.joined(separator:"、")}
        if r.kind=="API Key"{
            if let alias=r.tool?.alias,ToolRule.directAlias(alias){return "cove "+alias}
            return r.api.serviceName
        }
        if r.isFile{return r.guarded==true ? "需本机验证":"加密文件包"}
        if r.isNote{return r.protectedNote ? "需本机验证":"加密笔记"}
        if r.linked && !r.links.isEmpty{return "关联账号  ·  \(r.links.count) 个附加网址"}
        return r.host.isEmpty ? r.kind:r.host
    }
    private var toolbar:some View{
        HStack(spacing:7){
            Image(systemName:r.bin ? "trash":"folder").foregroundStyle(.secondary)
            Text(r.bin ? "回收站":m.groupNames[r.group] ?? "未分组").lineLimit(1).truncationMode(.middle)
            Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
            Text(r.kind).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength:4)
            if r.bin{Button("恢复"){m.restoreRow(r)}}
            else {
                Button{m.perform("star",row:r)}label:{
                    Image(systemName:r.star ? "star.fill":"star").foregroundStyle(r.star ? Color.orange:muted)
                }.buttonStyle(CoveIcon()).help("切换收藏").accessibilityLabel(r.star ? "取消收藏":"收藏")
                Button{m.draft=r}label:{Label("编辑",systemImage:"square.and.pencil").padding(.horizontal,4)}
                    .controlSize(.large).fixedSize()
                Button{m.moveToTrash([r.id])}label:{Image(systemName:"trash")}
                    .buttonStyle(CoveIcon()).disabled(m.stale || m.selecting).help("移至回收站，可撤销").accessibilityLabel("移至回收站")
            }
        }.padding(.horizontal,22).frame(height:62)
    }
    func line(_ label:String,_ value:String,hide:Bool=false)->some View {
        HStack(spacing:6){
            VStack(alignment:.leading,spacing:6){
                Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                if hide && !reveal {Text("••••••••••").tracking(2).accessibilityLabel("已隐藏")}
                else {Text(verbatim:value.isEmpty ? "未设置":value)
                    .font(hide ? .system(size:13,design:.monospaced):.system(size:14))
                    .lineLimit(label=="备注" ? nil:hide ? 8:3).fixedSize(horizontal:false,vertical:true)}
            }
            Spacer(minLength:2)
            if hide{RevealButton(visible:$reveal,field:label).disabled(value.isEmpty)}
            CopyButton(m:m,field:label,value:value).disabled(r.bin)
        }.padding(.vertical,13)
    }
    var body:some View{
        VStack(spacing:0){
            toolbar
            ScrollView{
                VStack(alignment:.leading,spacing:18){
                    HStack(spacing:14){
                        Badge(row:r,size:52)
                        VStack(alignment:.leading,spacing:5){
                            Text(r.label).font(.system(size:22,weight:.semibold)).lineLimit(2).truncationMode(.middle).help(r.label)
                            Text(subtitle).font(.system(size:13)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                        }
                        Spacer(minLength:0)
                    }.padding(.vertical,7)
                    if r.expired && r.kind != "API Key" {Label("已过期",systemImage:"clock.badge.exclamationmark").foregroundStyle(.orange)}
                    if r.bin {Text("恢复后可查看和使用这条记录。").foregroundStyle(.secondary)}
                    else {
                        if let server=r.server {ServerPanel(m:m,r:r,s:server)}
                        if r.isNote {NoteReader(m:m,r:r)}
                        fields
                    }
                    let tags=r.tags.filter{$0 != "Favorite"}
                    if !tags.isEmpty{
                        Label(tags.map{"#"+$0}.joined(separator:"   "),systemImage:"tag").foregroundStyle(.secondary).font(.callout)
                    }
                    if let date=ISO8601DateFormatter.fraction.date(from:r.changed){
                        Text("更新于 "+date.formatted()+"   ·   \(r.history) 个历史版本").font(.callout).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:760,alignment:.leading).padding(.horizontal,24).padding(.bottom,26).frame(maxWidth:.infinity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in reveal=false}
        .onChange(of:m.draft){_,_ in reveal=false}
        .onChange(of:r.changed){_,_ in reveal=false}
    }
    @ViewBuilder var fields:some View {
        VStack(spacing:0){
            if r.isKube{KubeCard(m:m,row:r)}else if r.isFile {
                FileCard(m:m,row:r)
            }else if r.kind=="API Key"{
                CredentialCard(m:m,row:r).id(r.id)
            }else{
            if r.kind=="SSH 密钥"{SSHKeyDetails(m:m,row:r).id(r.id);Divider()}
            if r.kind=="登录" || !r.user.isEmpty {line("用户名",m.account(r));if !r.isServer || !r.secret.isEmpty{Divider()}}
            if (!r.isNote && !r.isServer) || !r.secret.isEmpty {
                if let s=m.resolved(r) {line(r.kind=="SSH 密钥" ? "私钥":"密码",s,hide:true)}
                else {Text("无法解析此引用，请在 KeePassXC 检查。").padding()}
            }
            }
            if !r.url.isEmpty {Divider();line(r.kind=="登录" ? "登录网址":"地址",r.url)}
            if let token=TOTP(r.otp),!r.otp.isEmpty{
                Divider()
                TimelineView(.periodic(from:.now,by:1)){t in line("动态验证码 · \(token.period-Int(t.date.timeIntervalSince1970)%token.period) 秒",token.code(t.date))}
            }
            if !r.isNote && !r.notes.isEmpty {Divider();line("备注",r.notes)}
        }.padding(.horizontal,16).background(Color.primary.opacity(0.026),in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Color.primary.opacity(0.08)))
        if r.kind=="SSH 密钥" || r.kind=="API Key" {ToolCard(m:m,row:r)}
        if r.kind=="登录" {
            VStack(alignment:.leading,spacing:12){
                HStack{
                    Button{showLinks.toggle()}label:{
                        HStack(spacing:8){
                            Image(systemName:"link").foregroundStyle(.secondary)
                            Text("关联登录").font(.headline)
                            Image(systemName:showLinks ? "chevron.down":"chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).accessibilityLabel(showLinks ? "收起关联说明":"展开关联说明")
                    Spacer()
                    Button("管理关联"){m.draft=r}.buttonStyle(.link)
                }
                if showLinks{
                    Text("多个网站共用一组账号和密码时，可添加登录网址。改密后只需更新此条。").font(.callout).foregroundStyle(.secondary)
                    if r.ref.isEmpty && !r.secret.isEmpty {
                        Button("为其他用户名新建密码引用"){
                            m.draft=Row(group:r.group,secret:"{REF:P@I:"+r.id.uppercased()+"}",ref:r.id)
                        }.buttonStyle(.link)
                    }
                }
            }
            if !r.ref.isEmpty,let source=m.activeRow(r.ref){Button("密码来源 · "+source.label){m.filter("all");m.chosen=source.id}}
            if let d=r.loginDomains{
                VStack(alignment:.leading,spacing:8){
                    Label("泛域名",systemImage:"network").font(.headline)
                    Text(d.include.joined(separator:"\n")).font(.body.monospaced()).textSelection(.enabled)
                    if !d.exclude.isEmpty{Text("排除  "+d.exclude.joined(separator:"、")).foregroundStyle(.secondary)}
                    if !d.valid{Text("域名规则无效，已停用泛域名匹配。").foregroundStyle(.orange)}
                }.frame(maxWidth:.infinity,alignment:.leading).padding(14).background(subtle,in:RoundedRectangle(cornerRadius:12))
            }
            if !r.links.isEmpty{
                VStack(spacing:0){ForEach(r.links.indices,id:\.self){i in if i>0{Divider()};line(URL(string:r.links[i])?.host ?? "关联系统",r.links[i])}}.padding(.horizontal,16).background(subtle,in:RoundedRectangle(cornerRadius:12))
            }
        }
    }
}
extension ISO8601DateFormatter {
    static let fraction:ISO8601DateFormatter={let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime,.withFractionalSeconds];return f}()
}

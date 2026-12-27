import SwiftUI

extension ServerInfo {
    var tint:Color {
        switch environment{
        case "生产环境":return .red
        case "测试环境":return .orange
        case "开发环境":return .green
        default:return blue
        }
    }
}
struct ServerPanel:View {
    @ObservedObject var m:Library
    let r:Row,s:ServerInfo
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            HStack{
                Text(s.endpoint).font(.body.monospaced()).textSelection(.enabled)
                CopyButton(m:m,field:"主机地址",value:s.address)
                Spacer()
                if s.transport != "其他"{
                    Button{Task{await m.connect(r)}}label:{Label("连接",systemImage:m.approvalIcon)}
                        .buttonStyle(.borderedProminent).disabled(r.expired || !s.valid || m.savingChanges || m.stale)
                }
            }
            if !s.keyID.isEmpty || !r.ref.isEmpty{
                let id=s.keyID.isEmpty ? r.ref:s.keyID
                if let item=m.activeRow(id){
                    Button((s.keyID.isEmpty ? "密码来源 · ":"SSH 密钥 · ")+item.label){m.filter("all");m.chosen=id}.buttonStyle(.link)
                    if !s.keyID.isEmpty {
                        if let info=item.sshInfo {
                            Text(info.fingerprint).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            if item.tool==nil {Text("连接前请在密钥条目中开启 ssh-agent 授权。").font(.caption).foregroundStyle(.orange)}
                        }else{Text("请检查关联的 SSH 密钥对。").foregroundStyle(.orange)}
                    }
                }else{Text("关联凭据不可用").foregroundStyle(.orange)}
            }
            Divider()
            HStack{
                Text("同一主机").font(.headline);Spacer()
                Button("添加账号"){
                    var data=s;data.keyID=""
                    m.draft=Row(group:r.group,title:r.title,tags:r.tags.filter{$0 != "Favorite"},kind:"服务器",server:data)
                }
            }
            ForEach(m.serverAccounts(s.machine).filter{$0.id != r.id}){item in
                Button(m.account(item)+" · "+(item.server?.transport ?? "")+(item.label==s.address ? "":" · "+item.label)){
                    m.filter("server");m.chosen=item.id
                }.buttonStyle(.link)
            }
        }.padding(16).background(subtle,in:RoundedRectangle(cornerRadius:12))
    }
}

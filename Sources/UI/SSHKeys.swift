import SwiftUI

struct SSHKeyEditor:View {
    @ObservedObject var m:Library
    @Binding var row:Row
    @Binding var reveal:Bool
    @State private var confirm=false
    @State private var generating=false
    private func replace(_ generate:Bool){
        generating=generate
        if row.secret.isEmpty{apply(generate)}else{confirm=true}
    }
    private func apply(_ generate:Bool){
        let session=m.session
        do{
            let pair:SSHKeyPair
            let title:String
            if generate{
                pair=try SSHKeyPair.generate()
                title="Ed25519 · "+String((KeyInfo(pair.secret)?.fingerprint ?? "").suffix(8))
            }else{
                let panel=NSOpenPanel()
                panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh",isDirectory:true)
                panel.showsHiddenFiles=true
                panel.resolvesAliases=false
                panel.message="选择 OpenSSH 或未加口令的 RSA PEM 私钥。若有同名 .pub 文件，将一起核对。"
                panel.prompt="导入密钥对"
                guard panel.runModal() == .OK,let url=panel.url,m.opened,m.session==session else{return}
                pair=try SSHKeyPair.load(url)
                title=url.lastPathComponent
            }
            guard m.session==session,m.opened else{return}
            row.secret=pair.secret
            row.sshPublicKey=pair.publicKey
            if row.title.isEmpty{row.title=title}
            reveal=false;m.problem=""
        }catch{m.problem=(error as? SSHImportError)?.rawValue ?? SSHImportError.file.rawValue}
    }
    var body:some View{
        Section("SSH 密钥对"){
            let hosts=m.usingSSHKey(row.id)
            if hosts.isEmpty{
                HStack{
                    Button{replace(false)}label:{Label("从本机导入…",systemImage:"folder")}
                    Button{replace(true)}label:{Label("生成 Ed25519",systemImage:"key")}
                    Spacer()
                    Button(reveal ? "收起私钥":"手动填写"){reveal.toggle()}.buttonStyle(.link)
                }.confirmationDialog("替换编辑中的密钥对？保存后才会更新密码库。",isPresented:$confirm,titleVisibility:.visible){
                    Button("替换",role:.destructive){apply(generating)}
                    Button("取消",role:.cancel){}
                }
                if reveal{
                    TextEditor(text:Binding(get:{row.secret},set:{row.secret=$0;row.sshPublicKey=nil}))
                        .font(.system(.caption,design:.monospaced)).frame(height:110)
                }
            }else{
                Label("已关联 \(hosts.count) 个服务器账号。轮换时请新建密钥，再修改关联。",systemImage:"server.rack").font(.caption)
            }
            if let info=row.sshInfo{
                HStack{
                    Label(info.algorithm,systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Text(info.encrypted ? "加载时需原口令":"由密码库保护").foregroundStyle(.secondary)
                }
                Text(info.fingerprint).font(.callout.monospaced()).textSelection(.enabled)
            }else if !row.secret.isEmpty {
                Text("请检查 SSH 私钥格式和公钥是否匹配。").foregroundStyle(.orange)
            }
            Text("Cove 生成的密钥没有独立口令，随 KDBX 加密保存。保存后可复制公钥部署到服务器。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SSHKeyDetails:View{
    @ObservedObject var m:Library
    let row:Row
    @State private var expanded=false
    var body:some View{
        if let info=row.sshInfo,let value=row.publicIdentity{
            VStack(alignment:.leading,spacing:10){
                HStack{
                    Label("公钥",systemImage:"key").font(.headline)
                    Text(info.algorithm).font(.callout.monospaced()).foregroundStyle(.secondary)
                    Spacer()
                    Button{m.copy(value)}label:{Label("复制公钥",systemImage:"doc.on.doc")}
                }
                Text(info.fingerprint).font(.callout.monospaced()).textSelection(.enabled)
                DisclosureGroup("查看 OpenSSH 公钥",isExpanded:$expanded){
                    Text(verbatim:value).font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true).padding(.vertical,6)
                }.font(.callout)
                Divider()
                let hosts=m.usingSSHKey(row.id)
                HStack{
                    Text("关联服务器 · \(hosts.count)").font(.headline)
                    Spacer()
                    Button("新建服务器账号"){
                        m.problem=""
                        m.draft=Row(group:row.group,kind:"服务器",server:ServerInfo(keyID:row.id))
                    }.buttonStyle(.link).disabled(row.expired || m.stale)
                }
                if hosts.isEmpty{
                    Text("编辑已有服务器，在 SSH 或 SFTP 的认证方式中选择此密钥。").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(hosts){host in
                    Button{
                        m.filter("server")
                        if let s=host.server{m.collapsed.remove(m.byMachine ? s.machine:s.environment)}
                        m.chosen=host.id
                    }label:{
                        HStack{
                            Image(systemName:"server.rack")
                            Text(host.label).lineLimit(1)
                            Spacer()
                            Text(m.account(host)+"@"+(host.server?.endpoint ?? "")).font(.callout.monospaced()).lineLimit(1)
                            Image(systemName:"chevron.right").font(.caption)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.vertical,14)
        }else{
            Label("缺少可匹配的 OpenSSH 公钥，请检查密钥对。",systemImage:"exclamationmark.triangle")
                .foregroundStyle(.orange).padding(.vertical,12)
        }
    }
}

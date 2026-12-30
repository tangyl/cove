import SwiftUI
import CryptoKit

struct KubeCard:View {
    @ObservedObject var m:Library
    let row:Row
    private func field(_ name:String,_ value:String)->some View{
        HStack(alignment:.firstTextBaseline,spacing:12){
            Text(name).foregroundStyle(.secondary).frame(width:84,alignment:.leading)
            Text(verbatim:value).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            if let k=row.kube{
                HStack{
                    Label("集群连接",systemImage:"network").font(.headline)
                    Spacer()
                    if let warning=k.warning{Text(warning).foregroundStyle(.orange)}
                }
                field("上下文",k.context)
                field("集群",k.cluster)
                field("API 地址",k.server)
                field("命名空间",k.namespace)
                field("身份",k.identity)
                if let eks=k.eks{
                    field("AWS EKS",eks.name+" · "+eks.region)
                    field("AWS 凭据",m.activeRow(eks.credentialID ?? "")?.label ?? "待关联")
                }
                if let end=k.expires{field("有效期至",Date(timeIntervalSince1970:Double(end)).formatted())}
                else if k.token != nil{field("有效期","由集群判定")}
                if !k.ca.isEmpty,let ca=Data(base64Encoded:k.ca){
                    DisclosureGroup("CA 文件指纹"){
                        Text(SHA256.hash(data:ca).map{String(format:"%02x",$0)}.joined()).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }else{field("TLS 信任","系统证书")}
                Divider()
                HStack{
                    Label("kubectl",systemImage:"terminal").font(.headline)
                    Text(row.tool==nil ? "未启用":"已绑定").foregroundStyle(row.tool==nil ? Color.secondary:Color.green)
                    Spacer()
                    Button("管理授权"){m.draft=row}.buttonStyle(.link)
                }
                if let rule=row.tool{
                    Text(verbatim:rule.program).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack{
                    Text(verbatim:k.example).font(.body.monospaced()).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    CopyButton(m:m,field:"示例命令",value:k.example)
                }.padding(10).background(blue.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
                if row.tool != nil{ToolInstructions(kubernetes:true)}
                Text("Pod 和节点查询可按命令记住，其他受支持的操作需逐次审批。集群权限由 RBAC 控制。").font(.callout).foregroundStyle(.secondary)
                Button("重新导入 kubeconfig…"){Task{await m.reviewKubeImport()}}.buttonStyle(.link).disabled(!m.canImportKube)
            }else{Label("无法解析配置，命令授权已停用。请重新导入。",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)}
        }.padding(.vertical,16)
    }
}

struct KubeEditor:View {
    @ObservedObject var m:Library
    @State var row:Row
    @State private var profile:KubeProfile?
    @State private var checking=false
    private func bind(_ path:String){
        let token=m.session
        checking=true
        Task{
            let rule=await Task.detached(priority:.userInitiated){try? KubeProfile.binding(path)}.value
            guard m.session==token,m.draft?.id==row.id else{return}
            checking=false
            guard let rule else{m.problem="找不到可验证的 kubectl。可通过 Homebrew 安装 kubernetes-cli 后重试。";return}
            row.tool=rule;m.problem=""
        }
    }
    private var aws:[Row]{
        m.rows.filter{!$0.bin && !$0.credentialExpired && $0.kind=="API Key" && $0.api.provider=="AWS" && $0.tool?.allowExec==true && $0.tool.map{URL(fileURLWithPath:$0.program).lastPathComponent=="aws"}==true}
    }
    private func save(){
        guard let k=profile,k.valid,let payload=k.payload else{m.problem="请检查上下文名称与命名空间。";return}
        if row.tool != nil,let eks=k.eks,!aws.contains(where:{$0.id==eks.credentialID}){
            m.problem="请先选择已绑定 aws 的凭据，或关闭 kubectl。";return
        }
        row.title=row.title.trimmingCharacters(in:.whitespacesAndNewlines)
        row.kubePayload=payload
        m.perform("edit",row:row)
    }
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            Label("Kubernetes",systemImage:"hexagon").font(.title2.bold())
            if let k=Binding($profile){
                Form{
                    Section("上下文"){
                        TextField("标题",text:$row.title)
                        Picker("分组",selection:$row.group){ForEach(m.groups){g in Text(g.name).tag(g.id)}}
                        TextField("命令行名称",text:k.context)
                        TextField("命名空间",text:k.namespace)
                        Toggle("用作默认上下文",isOn:k.preferred)
                        if let other=m.rows.first(where:{!$0.bin && $0.id != row.id && $0.kube?.preferred==true}){
                            Text("当前默认项为「"+other.label+"」。请先在原条目关闭默认设置。").font(.callout).foregroundStyle(.secondary)
                        }
                        LabeledContent("API 地址",value:k.wrappedValue.server)
                        LabeledContent("身份",value:k.wrappedValue.identity+" · "+k.wrappedValue.method)
                    }
                    if let eks=k.wrappedValue.eks{
                        Section("EKS · "+eks.name+" / "+eks.region){
                            Picker("AWS 凭据",selection:Binding(get:{profile?.eks?.credentialID ?? ""},set:{profile?.eks?.credentialID=$0.isEmpty ? nil:$0})){
                                Text("未关联").tag("")
                                ForEach(aws){r in Text(r.label).tag(r.id)}
                            }
                            Text("仅运行已绑定的 AWS CLI 获取短期令牌。每次请求都要审批。").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Section("本机程序"){
                        Toggle("允许申请 kubectl 授权",isOn:Binding(get:{row.tool != nil},set:{if $0{bind("kubectl")}else{row.tool=nil}}))
                        if let rule=row.tool{
                            Text(verbatim:rule.program).font(.callout.monospaced()).textSelection(.enabled)
                            Text(rule.signatureLabel ?? "SHA-256").foregroundStyle(.secondary)
                            Text(verbatim:rule.digest).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        HStack{
                            Button("自动查找并绑定"){bind("kubectl")}
                            Button("选择 kubectl…"){
                                let panel=NSOpenPanel();panel.showsHiddenFiles=true
                                if panel.runModal() == .OK,let url=panel.url{bind(url.path)}
                            }
                            if checking{ProgressView().controlSize(.small)}
                        }
                    }
                }.formStyle(.grouped)
            }else{Text("配置异常，请重新导入。")}
            if !m.problem.isEmpty{Text(m.problem).foregroundStyle(.orange)}
            HStack{
                Spacer()
                Button("取消"){m.finishDraft();m.draft=nil;m.problem=""}.keyboardShortcut(.cancelAction)
                Button("保存"){save()}.keyboardShortcut(.defaultAction).disabled(profile==nil || checking || row.title.isEmpty)
            }
        }.padding(20).frame(width:580,height:610).disabled(m.busy || checking).interactiveDismissDisabled()
            .onAppear{profile=row.kube}
    }
}

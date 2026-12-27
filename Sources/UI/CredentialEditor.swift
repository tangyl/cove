import SwiftUI

struct CredentialEditor:View{
    @Binding var row:Row
    @Binding var c:Credential
    var fromCLI=false
    @State private var pending:String?
    @State private var confirm=false
    func binding(_ index:Int,_ key:WritableKeyPath<CredentialField,String>)->Binding<String>{
        Binding(get:{c.fields.indices.contains(index) ? c.fields[index][keyPath:key]:""},
                set:{if c.fields.indices.contains(index){c.fields[index][keyPath:key]=$0}})
    }
    func switchTemplate(_ name:String){
        c=Credential(provider:name,environment:c.environment,account:c.account)
        if let git=c.git{c.fields=git.template}else if c.custom{c.fields=[CredentialField()]}
        row.secret="";row.user="";row.tool=fromCLI ? nil:c.git?.rule
    }
    var body:some View{
        Section("凭据模板"){
            Picker("服务商",selection:Binding(get:{c.provider},set:{name in
                guard name != c.provider else{return}
                if !row.secret.isEmpty || !c.identifier.isEmpty || !row.user.isEmpty || !c.token.isEmpty || !c.fields.isEmpty || row.tool != nil{
                    pending=name;confirm=true
                }else{switchTemplate(name)}
            })){
                ForEach(Credential.providers,id:\.self){name in Text(GitService(rawValue:name).map{name+" · "+$0.command} ?? name).tag(name)}
            }.disabled(!row.id.isEmpty && !c.single)
            .confirmationDialog("切换模板会清空当前输入的密钥、提醒和授权设置。保存后才会写入密码库。",isPresented:$confirm,titleVisibility:.visible){
                Button("切换并重新填写",role:.destructive){if let pending{switchTemplate(pending)}}
                Button("取消",role:.cancel){}
            }
            Picker("环境",selection:$c.environment){ForEach(Credential.environments,id:\.self){Text($0)}}.pickerStyle(.segmented)
            TextField("账号",text:$c.account,prompt:Text(c.provider=="阿里云" ? "例如 RAM 用户或账号别名":"可选 · 账号名称"))
            if c.single {
                TextField("环境变量",text:$row.user,prompt:Text("例如 SERVICE_API_KEY"))
                SecureField("密钥",text:$row.secret)
            }
            if let git=c.git,c.fields.count==2 {
                SecureField("访问令牌",text:binding(0,\.value))
                TextField("主机名",text:Binding(get:{c.fields.last?.value ?? ""},set:{host in
                    guard c.fields.count==2 else{return}
                    c.fields[1].value=host
                    c.fields[0].name=git.tokenKey(host)
                }),prompt:Text(git.defaultHost))
                Text(c.fields[0].name+" · "+git.hostKey+"  ·  请核对令牌对应的主机。").font(.caption).foregroundStyle(.secondary)
            }else if c.single || c.custom {
                if let git=c.recognizedGit{Text("已识别 "+git.rawValue+" · "+git.command).font(.caption)}
                ForEach(c.fields.indices,id:\.self){index in
                    HStack{
                        let setting=c.fields[index].configuration==true
                        TextField(setting ? "配置变量":"密钥变量",text:binding(index,\.name),prompt:Text(setting ? "SERVICE_HOST":"SERVICE_TOKEN"))
                        if setting {TextField("配置值",text:binding(index,\.value),prompt:Text("git.example.com")).labelsHidden()}
                        else {SecureField("密钥",text:binding(index,\.value)).labelsHidden()}
                        Button{if c.fields.indices.contains(index){c.fields.remove(at:index)}}label:{Image(systemName:"minus.circle")}.disabled(c.custom && c.fields.count==1)
                    }
                }
                HStack {
                    Button("添加配置变量"){c.fields.append(CredentialField(configuration:true))}
                    Button("添加密钥变量"){c.fields.append(CredentialField())}
                }
                Text("配置值会显示在详情和审批中，请勿填写密钥。支持 _HOST、_PORT、_URL、_ENDPOINT、_REGION、_PROJECT、_NAMESPACE、_MODEL、_VERSION。").font(.caption).foregroundStyle(.secondary)
            }else{
                SecureField(c.labels[0],text:$c.identifier)
                SecureField(c.labels[1],text:$row.secret)
                if c.cloud{
                    TextField("默认区域",text:$c.region,prompt:Text("可选"))
                    SecureField("临时令牌",text:$c.token,prompt:Text("可选 · Security Token"))
                        .onChange(of:c.token){old,new in if old.isEmpty && !new.isEmpty && c.expires==nil {c.expires=Int(Date().timeIntervalSince1970)}}
                    if !c.token.isEmpty {Text("请按签发信息填写到期时间，过期后将停止命令行授权。").font(.caption).foregroundStyle(.orange)}
                    if !row.id.isEmpty{Text("轮换时同时替换 ID、密钥及临时令牌。").font(.caption)}
                }
            }
        }
        Section("提醒与有效期"){
            CredentialDate(title:"到期时间",value:$c.expires,days:30,required:!c.token.isEmpty)
            CredentialDate(title:"轮换提醒",value:$c.rotate,days:90)
            Text("提前 7 天在 Cove 内提醒。轮换提醒不会停用凭据或修改云端密钥。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct CredentialDate:View {
    let title:String
    @Binding var value:Int?
    let days:Int
    var required=false
    var body:some View{
        HStack{
            Toggle(title,isOn:Binding(get:{value != nil},set:{enabled in
                value=enabled ? Int(Date().timeIntervalSince1970)+days*86400:nil
            })).disabled(required)
            Spacer()
            if let current=value {
                DatePicker(title,selection:Binding(get:{Date(timeIntervalSince1970:Double(current))},set:{value=Int($0.timeIntervalSince1970)}),displayedComponents:[.date,.hourAndMinute]).labelsHidden()
            }
        }
    }
}

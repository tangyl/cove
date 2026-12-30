import SwiftUI

struct ToolEditor:View {
    @ObservedObject var m:Library
    @Binding var row:Row
    var provider=""
    func select(_ folder:Bool)->URL?{
        let picker=NSOpenPanel()
        picker.allowsMultipleSelection=false;picker.canChooseDirectories=folder;picker.canChooseFiles = !folder
        picker.showsHiddenFiles=true
        return picker.runModal() == .OK ? picker.url?.resolvingSymlinksInPath():nil
    }
    func bind(_ input:String,_ rule:Binding<ToolRule>){
        do{
            rule.wrappedValue=try rule.wrappedValue.bindingProgram(input)
            m.problem=""
        }catch{m.problem="找不到可执行程序或签名无效，请核对名称或手动选择文件。"}
    }
    func programEditor(_ rule:Binding<ToolRule>)->some View{
        let entry=rule.wrappedValue
        let input=entry.automaticAliyun==true ? "aliyun":entry.launcher ?? entry.program
        return VStack(alignment:.leading,spacing:6){
            HStack {
                TextField("授权程序",text:Binding(get:{
                    let r=rule.wrappedValue
                    return r.automaticAliyun==true ? "aliyun":r.launcher ?? r.program
                },set:{name in
                    var r=rule.wrappedValue
                    r.automaticAliyun=nil;r.launcher=nil;r.signatureLabel=nil;r.program=name;r.digest=""
                    rule.wrappedValue=r
                }),prompt:Text("输入命令名，如 glab，或绝对路径"))
                Button(entry.digest.isEmpty ? "查找":"重新绑定"){bind(input,rule)}
                Button("选择…"){if let url=select(false){bind(url.path,rule)}}
            }
            if entry.digest.isEmpty {
                Text("保存时自动按 PATH 和常用安装目录查找，建议先点查找核对路径。").font(.caption).foregroundStyle(.secondary)
            }else{
                Text(entry.program).textSelection(.enabled).font(.caption.monospaced())
                Text(entry.signatureLabel ?? "已绑定文件指纹").font(.caption)
                Text("SHA-256  "+entry.digest).font(.caption2.monospaced()).textSelection(.enabled)
                Text("程序变化会阻止调用。确认升级来源可信后再重新绑定。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    func defaultRule()->ToolRule{
        if let request=m.creation,request.kind==row.kind,
           let rule=request.suggestion(for:row.kind=="SSH 密钥" ? "单密钥":provider){return rule}
        if provider=="阿里云"{return ToolRule(allowExec:true,automaticAliyun:true)}
        return GitService(rawValue:provider)?.rule ?? ToolRule()
    }
    var body:some View{
        Section{
            if let request=m.creation,row.tool==nil,request.kind==row.kind,
               let suggestion=request.suggestion(for:row.kind=="SSH 密钥" ? "单密钥":provider){
                let labels=[suggestion.alias.isEmpty ? nil:"别名 "+suggestion.alias,request.program.map{"程序 "+$0}].compactMap{$0}
                Label("命令行建议 · "+labels.joined(separator:"  ·  "),systemImage:"terminal").font(.callout)
                Text("尚未授权。开启后请核对程序来源和别名。").font(.caption).foregroundStyle(.secondary)
            }
            Text("保存后，密钥会随当前 KDBX 数据库同步。").font(.caption).foregroundStyle(.secondary)
            Toggle(row.kind=="SSH 密钥" ? "允许限时加载到 ssh-agent":"允许命令行调用",isOn:Binding(get:{row.tool != nil},set:{row.tool=$0 ? defaultRule():nil}))
            if let rule=Binding($row.tool) {
                TextField("调用别名",text:rule.alias,prompt:Text("例如 work-dev"))
                Text("默认使用 cove 加别名调用，不创建同名文件。create、exec、run、agent 为内置命令。").font(.caption).foregroundStyle(.secondary)
                if row.kind=="API Key"{
                    LabeledContent("项目目录"){
                        Text(rule.wrappedValue.project.isEmpty ? "调用时确认":rule.wrappedValue.project).lineLimit(1).truncationMode(.middle)
                        if !rule.wrappedValue.project.isEmpty {Button("取消限制"){rule.wrappedValue.project=""}}
                        Button("选择…"){if let url=select(true){rule.wrappedValue.project=url.path}}
                    }
                    programEditor(rule)
                    if provider=="阿里云" {
                        Button("查找阿里云 CLI"){bind(ToolRule.aliyunPath ?? "aliyun",rule)}
                    }
                    Toggle("允许 cove exec 传入参数并显示终端输出",isOn:Binding(get:{rule.wrappedValue.allowExec==true},set:{rule.wrappedValue.allowExec=$0}))
                    Text(rule.wrappedValue.allowExec==true ? "用 cove 加别名替代原 CLI 名称，参数照常写。等待本人审批后，Cove 向绑定程序提供密钥。程序及其子进程都能读取密钥，请仅绑定可信 CLI。":"cove run 只运行已绑定的程序，不传入参数，不回显输出。").font(.caption).foregroundStyle(.secondary)
                }else{
                    Text("每次均需本机验证和确认。加载后 5 分钟内，能访问此代理的程序都可请求签名。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

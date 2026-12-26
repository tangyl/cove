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
    func importKey(){
        guard let url=select(false) else{return}
        do {
            let info=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
            guard info.isRegularFile==true,(info.fileSize ?? 131072)<131072 else{throw Failure.invalid}
            let value=try String(contentsOf:url,encoding:.utf8)
            guard KeyInfo(value) != nil else{throw Failure.invalid}
            row.secret=value
            if row.title.isEmpty{row.title=url.lastPathComponent}
            m.problem=""
        }catch{m.problem="请选择单个 OpenSSH 格式的私钥文件。"}
    }
    var body:some View{
        Section{
            if row.kind=="SSH 密钥"{
                Button("从文件选择 OpenSSH 私钥…",action:importKey)
                if let k=KeyInfo(row.secret){Text(k.fingerprint).font(.caption.monospaced()).textSelection(.enabled)}
            }
            Text("保存后，密钥会随当前 KDBX 数据库同步。").font(.caption).foregroundStyle(.secondary)
            Toggle(row.kind=="SSH 密钥" ? "允许限时加载到 ssh-agent":"允许命令行调用",isOn:Binding(get:{row.tool != nil},set:{row.tool=$0 ? (provider=="阿里云" ? ToolRule(allowExec:true,automaticAliyun:true):GitService(rawValue:provider)?.rule ?? ToolRule()):nil}))
            if let rule=Binding($row.tool) {
                TextField("调用别名",text:rule.alias,prompt:Text("例如 work-dev"))
                Text("默认使用 cove 加别名调用，不创建同名文件。exec、run、agent 为内置命令。").font(.caption).foregroundStyle(.secondary)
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
                    Text(rule.wrappedValue.allowExec==true ? "首次调用时核对完整参数。程序及其子进程可读取密钥，输出会直接显示。请绑定可信 CLI，避免绑定 Shell 或解释器。":"cove run 只运行已绑定的程序，不传入参数，不回显输出。").font(.caption).foregroundStyle(.secondary)
                }else{
                    Text("每次均需 Touch ID 和确认。加载后 5 分钟内，能访问此代理的程序都可请求签名。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

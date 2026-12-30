import SwiftUI

struct ToolCard:View {
    @ObservedObject var m:Library
    let row:Row
    @State private var expanded=false

    private func metadata(_ name:String,_ text:String)->some View{
        HStack(alignment:.firstTextBaseline,spacing:10){
            Text(name).font(.callout).foregroundStyle(.secondary).frame(width:54,alignment:.leading)
            Text(verbatim:text).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private func command(_ text:String)->some View{
        HStack(spacing:8){
            Text("$").foregroundStyle(.secondary)
            Text(verbatim:text).fontWeight(.medium).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:2)
            CopyButton(m:m,field:"命令",value:text).disabled(!ToolRule.validAlias(row.tool?.alias ?? ""))
        }.font(.body.monospaced()).padding(.leading,12).padding(.trailing,6).padding(.vertical,5)
            .background(blue.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
    }
    @ViewBuilder private func details(_ rule:ToolRule)->some View{
        VStack(alignment:.leading,spacing:11){
            if row.kind=="API Key"{
                metadata("传入变量",row.api.items(row).map{$0.name}.joined(separator:"\n"))
                if !rule.digest.isEmpty{metadata("SHA-256",rule.digest)}
            }
            if let file=m.file {
                let linked=ShortcutManager.installed?.owns(rule.alias)==true
                if linked && !m.savingChanges {
                    let quick=rule.alias+rule.cliExampleSuffix
                    command(quick)
                }
                Button(linked ? "移除本机快捷链接":"另建本机快捷链接"){
                    m.syncShortcuts(m.rows,file:file,create:linked ? nil:rule.alias,remove:linked ? rule.alias:nil)
                }.buttonStyle(.link).disabled(m.savingChanges || m.busy || m.stale)
            }
        }.padding(.top,10)
    }
    var body:some View {
        let ssh=row.kind=="SSH 密钥"
        VStack(alignment:.leading,spacing:12){
            HStack{
                Label(ssh ? "ssh-agent":"命令行授权",systemImage:"terminal").font(.headline)
                Spacer()
                Button("管理"){m.draft=row}.buttonStyle(.link)
            }
            if let rule=row.tool{
                if let error=m.shortcutErrors[rule.alias]{Text(error).foregroundStyle(.orange)}
                command(rule.exampleCommand(row))
                if ssh{
                    Button("加载到系统代理 · 5 分钟"){Task{await m.useTool(["action":"agent","alias":rule.alias])}}.disabled(m.savingChanges || m.stale)
                }else{
                    metadata("程序",rule.automaticAliyun==true ? "自动识别 aliyun":rule.program)
                    metadata("目录",rule.project.isEmpty ? "调用时确认":rule.project)
                    if rule.automaticAliyun==true{Text("请点管理，核对程序并保存以绑定指纹。").foregroundStyle(.orange)}
                    else if !rule.digest.isEmpty{
                        Label(rule.signatureLabel ?? "已绑定文件指纹",systemImage:"checkmark.shield")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                DisclosureGroup(ssh ? "本机快捷链接":"变量、程序指纹与快捷链接",isExpanded:$expanded){
                    if expanded{details(rule)}
                }.font(.callout)
                if !ssh{
                    if rule.allowExec==true{
                        ToolInstructions()
                    }else{
                        Text("Cove 为固定程序提供密钥。请在终端等待本人审批，固定程序不接受额外参数。").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }else{Text("调用已关闭。点击管理设置按次授权。").foregroundStyle(.secondary)}
        }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Color.primary.opacity(0.10)))
    }
}

struct ToolInstructions:View {
    @State private var copied=false
    var kubernetes=false
    var body:some View{
        VStack(alignment:.leading,spacing:6){
            Text(kubernetes ? "用 cove kubectl 替代 kubectl，Cove 管理集群凭据。":"用 cove 加别名替代原 CLI 名称，参数照常写。Cove 负责提供密钥。")
                .fixedSize(horizontal:false,vertical:true)
            Text("提示待审批时，请保持命令运行，等本人批准或拒绝。")
                .fixedSize(horizontal:false,vertical:true)
            Button(copied ? "已复制调用指引":"复制给 AI 的调用指引"){
                let pasteboard=NSPasteboard.general
                pasteboard.clearContents()
                copied=pasteboard.setString(ToolGuide.agent,forType:.string)
                DispatchQueue.main.asyncAfter(deadline:.now()+2){copied=false}
            }.buttonStyle(.link)
                .help("复制通用示例和等待审批的规则，不包含库中数据。")
        }.font(.callout).foregroundStyle(.secondary)
    }
}

import SwiftUI

struct DomainSuggestion:View {
    @ObservedObject var m:Library
    let pattern:String
    @State private var selectedID=""
    @State private var confirming=false
    @State private var summary=""
    var disabled:Bool {
        guard let row=m.selected,row.kind=="登录",!row.bin,!row.expired else{return true}
        return m.savingChanges || m.stale || m.selecting || m.edgeActive || m.busy
    }
    func begin(){
        guard let row=m.selected,!disabled else{return}
        selectedID=row.id
        summary="\(row.label) · \(m.account(row))\n允许 \(pattern) 的各级 HTTPS 子域名申请填充。每次仍需核对网站和账号。"
        confirming=true
    }
    func bindLogin(){
        guard !disabled,var chosen=m.selected,chosen.id==selectedID,
              BrowserPolicy.source(chosen,m.rows)?.secret.isEmpty==false,
              BrowserPolicy.account(chosen,m.rows)?.isEmpty==false else{m.problem="请先选择有账号和密码的有效登录记录。";return}
        var domains=chosen.loginDomains ?? LoginDomains()
        if domains.include.contains(pattern){m.domainSuggestion=nil;m.message("此账号已关联该域名");return}
        domains.include.append(pattern);chosen.loginDomains=domains
        m.perform("edit",row:chosen){success in
            if success{m.domainSuggestion=nil;m.message("已绑定泛域名")}
        }
    }
    var body:some View {
        HStack(spacing:12){
            Image(systemName:"network").foregroundStyle(blue)
            Text("泛域名").bold()
            Text(pattern).font(.body.monospaced())
            Divider().frame(height:16)
            Text("请在列表中选择登录账号").foregroundStyle(.secondary)
            Spacer()
            Button("绑定所选账号",action:begin).disabled(disabled)
            .confirmationDialog("绑定泛域名",isPresented:$confirming,titleVisibility:.visible){
                Button("确认绑定",action:bindLogin)
                Button("取消",role:.cancel){}
            }message:{Text(verbatim:summary)}
            Button("关闭"){m.domainSuggestion=nil}.buttonStyle(.link)
        }.padding(12).background(blue.opacity(0.08))
    }
}

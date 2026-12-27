import SwiftUI

struct PINSettingsButton:View {
    @ObservedObject var m:Library
    @State private var showing=false
    var body:some View{
        Button{showing=true}label:{
            Label(m.pinSession != nil ? "管理 PIN":"设置 PIN",systemImage:"number.square")
        }.disabled(!m.canManagePIN)
        .sheet(isPresented:$showing){PINSetup(m:m)}
        .onReceive(m.$opened){if !$0{showing=false}}
    }
}

private struct PINSetup:View {
    @ObservedObject var m:Library
    @Environment(\.dismiss) private var dismiss
    @State private var master=""
    @State private var pin=""
    @State private var again=""
    @State private var error=""
    @State private var remove=false
    @State private var working=false
    @FocusState private var first:Bool
    func clear(){master="";pin="";again=""}
    func save(){
        guard !working,m.canManagePIN else{return}
        let original=m.session
        working=true;error=""
        Task{
            defer{working=false;clear()}
            do{
                try await m.configurePIN(master:master,newPIN:remove ? nil:pin,repeatPIN:again)
                guard m.session==original else{return}
                m.message(remove ? "已关闭本机 PIN":"已启用本机 PIN")
                dismiss()
            }catch let issue as PINIssue{error=issue.message;first=true}
            catch{self.error=PINIssue.storage.message;first=true}
        }
    }
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            HStack(spacing:12){
                Image(systemName:"number.square.fill").font(.system(size:36)).foregroundStyle(blue)
                VStack(alignment:.leading,spacing:4){
                    Text(remove ? "关闭 PIN":m.pinSession != nil ? "修改 PIN":m.requiresLid ? "设置合盖 PIN":"设置本机 PIN").font(.title2.bold())
                    Text(m.file?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
            }
            Text(remove ? "将移除当前库的本机 PIN。主密码和密码库内容不变。":m.requiresLid ? "仅在合盖且外接屏幕工作时，用 PIN 解锁和审批。开盖后恢复原来的验证方式。每次启动先完整解锁一次，连续输错 5 次后需重新输入主密码。":"每次启动后先用主密码解锁。在此之后，可用 PIN 解锁当前库和批准请求。连续输错 5 次后需重新输入主密码。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            SecureField("当前密码库的主密码",text:$master).focused($first)
            if !remove{
                SecureField("新 PIN · 6 至 12 位数字",text:$pin)
                SecureField("再次输入 PIN",text:$again).onSubmit(save)
            }
            if !error.isEmpty{Text(error).font(.callout).foregroundStyle(.orange)}
            HStack{
                if m.pinSession != nil{Button(remove ? "返回修改":"关闭 PIN…"){remove.toggle();clear();error="";first=true}.buttonStyle(.link)}
                Spacer()
                Button("取消"){clear();dismiss()}.keyboardShortcut(.cancelAction)
                Button(remove ? "确认关闭":"保存 PIN",action:save).buttonStyle(.borderedProminent)
                    .disabled(master.isEmpty || (!remove && (pin.isEmpty || again.isEmpty)))
            }
        }.textFieldStyle(.roundedBorder).controlSize(.large).padding(24).frame(width:420)
        .disabled(working || !m.canManagePIN).interactiveDismissDisabled(working)
        .onAppear{first=true}
        .onDisappear{clear()}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in clear()}
    }
}

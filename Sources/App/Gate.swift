import SwiftUI

struct Hills:View {
    var body:some View {
        Canvas{ctx,size in
            let w=size.width,h=size.height
            ctx.fill(Path(ellipseIn:CGRect(x:w*0.71,y:h*0.14,width:h*0.36,height:h*0.36)),with:.color(Color(red:1,green:0.97,blue:0.84)))
            for (i,points) in [[0.0,0.48,0.36,0.68,0.76,0.36,1.0],[0.0,0.07,0.27,0.54,0.79,0.64,1.0],[0.13,0.04,0.57,0.1,0.71,0.38,1.0]].enumerated(){
                var path=Path();path.move(to:.init(x:w*points[0],y:h))
                path.addCurve(to:.init(x:w,y:h*points[5]),control1:.init(x:w*points[2],y:h*points[1]),control2:.init(x:w*points[4],y:h*points[3]))
                path.addLine(to:.init(x:w,y:h));path.closeSubpath()
                ctx.fill(path,with:.color(blue.opacity([0.14,0.24,0.56][i])))
            }
        }
    }
}
struct Gate:View {
    @AppStorage("idleMinutes") private var idle=5
    @ObservedObject var m:Library
    @State private var pw=""
    @State private var repeatPW=""
    @FocusState var typing:Bool
    @State private var useMaster=false
    @State private var fromCloud=false
    private var pinMode:Bool{m.usingPIN && !m.creating && !useMaster && !fromCloud}
    func unlock(){
        guard !pw.isEmpty,!m.busy,!m.savingChanges,!m.edgeActive else{return}
        if pinMode{m.unlockPIN(pw);pw="";return}
        if m.creating && (pw != repeatPW || pw.count<12){m.problem="请使用至少 12 个字符的新主密码，两次输入须一致。";return}
        m.pendingWindowUnlock=false
        m.perform(m.creating ? "create":"open",pw:pw,fromCloud:fromCloud);pw="";repeatPW=""
    }
    var body:some View {
        ZStack(alignment:.bottomTrailing){
            LinearGradient(colors:[blue.opacity(0.12),card,blue.opacity(0.12)],startPoint:.topLeading,endPoint:.bottomTrailing)
            Hills().frame(height:210).opacity(0.38)
            VStack(spacing:16){
                Mark(size:58).shadow(color:blue.opacity(0.18),radius:12,y:6)
                Text(m.creating ? "创建加密数据库":"Cove").font(.system(size:28,weight:.bold,design:.rounded))
                if let request=m.creation {
                    HStack{
                        Label("命令行请求新建 "+request.kind,systemImage:"terminal")
                        Button("取消"){m.resetCreation()}.buttonStyle(.link)
                    }.font(.callout)
                }
                if m.savingChanges {HStack{ProgressView().controlSize(.small);Text("已锁定 · 正在完成后台保存")}}
                if let url=m.file {
                    Label(url.lastPathComponent,systemImage:"lock.doc").font(.headline).lineLimit(1).truncationMode(.middle).help(url.path)
                    Text(url==Library.fallback ? "iCloud Drive  /  Cove":url.deletingLastPathComponent().path.replacingOccurrences(of:NSHomeDirectory(),with:"~")).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                    if !m.creating && m.touchUnlockReady && !fromCloud {
                        Button{pw="";m.authenticateVault(enroll:false)}label:{
                            Label("使用 Touch ID 解锁",systemImage:"touchid").frame(maxWidth:.infinity)
                        }.controlSize(.large)
                    }
                    if !m.creating,let copy=VaultReplica.forFile(url){
                        if copy.hasPending{
                            Label("本机有待同步修改，解锁后继续",systemImage:"icloud.and.arrow.up").font(.caption)
                        }else if copy.hasBase || fromCloud{
                            Toggle("用主密码从 iCloud 重新打开",isOn:Binding(get:{fromCloud},set:{value in
                                fromCloud=value
                                if value{useMaster=true;pw=""}
                            })).toggleStyle(.checkbox)
                                .help("在其他设备更改主密码后使用。验证通过后更新本机副本。")
                        }
                    }
                    SecureField(m.creating ? "新主密码（至少 12 个字符）":pinMode ? "输入本机 PIN":"输入主密码",text:$pw).focused($typing).onSubmit{if !m.creating{unlock()}}
                    if m.creating {SecureField("再次输入",text:$repeatPW).onSubmit(unlock)}
                    Button(action:unlock){Text(m.creating ? "创建 KDBX 4.1":pinMode ? "用 PIN 解锁":"解锁密码库").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).disabled(pw.isEmpty)
                } else {Text("选择已有的 KDBX 文件，或创建一个新库。").foregroundStyle(.secondary)}
                if m.file != nil && !m.creating && !fromCloud && (!m.touchUnlockReady || m.lid.down) {
                    if m.usingPIN{
                        Button(pinMode ? "改用主密码":"改用 PIN"){
                            pw="";m.problem="";useMaster.toggle();typing=true
                        }.buttonStyle(.link)
                    }else if m.pinBlocked{
                        Text("用主密码解锁后可再次使用 PIN。").font(.caption).foregroundStyle(.secondary)
                    }else if m.lid == .external{
                        Text("先用主密码或可用的 Touch ID 解锁一次，之后可用已设置的合盖 PIN。").font(.caption).foregroundStyle(.secondary)
                    }else{
                        Text(m.offersPIN ? "请先使用主密码，解锁后可在「设置 → 安全」管理 PIN。":"用主密码解锁后，可在左下角开启 Touch ID")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !m.problem.isEmpty {Text(m.problem).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)}
                HStack(spacing:24){
                    Button("选择其他库"){m.choose(false)}
                    Button("新建数据库"){m.choose(true)}
                }.buttonStyle(.link).controlSize(.regular)
                Text("在本机解锁  ·  \(idle) 分钟无操作后锁定").font(.caption).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(m.busy || m.savingChanges || m.mergeWriting || m.reviewPanel != nil)
                .padding(38).frame(width:426).background(card,in:RoundedRectangle(cornerRadius:24)).shadow(color:blue.opacity(0.12),radius:28,y:12)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }.overlay(alignment:.top){
            if let panel=m.reviewPanel{
                Button{panel.reveal()}label:{Label("查看待审批请求",systemImage:m.approvalIcon)}
                    .controlSize(.large).padding(.top,16)
            }
        }.onAppear{typing=true}
        .onReceive(m.$lid.dropFirst()){_ in if !m.creating{pw="";useMaster=false}}
        .onReceive(m.$file.dropFirst()){_ in pw="";repeatPW="";useMaster=false;fromCloud=false}
        .onReceive(m.$pinSession.dropFirst()){_ in pw="";useMaster=false}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in if pinMode{pw=""}}
    }
}

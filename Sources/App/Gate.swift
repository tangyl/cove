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
    func unlock(){
        guard !pw.isEmpty,!m.busy,!m.savingChanges else{return}
        if m.creating && (pw != repeatPW || pw.count<12){m.problem="请使用至少 12 个字符的新主密码，两次输入须一致。";return}
        m.pendingWindowUnlock=false
        m.perform(m.creating ? "create":"open",pw:pw);pw="";repeatPW=""
    }
    var body:some View {
        ZStack(alignment:.bottomTrailing){
            LinearGradient(colors:[blue.opacity(0.12),card,blue.opacity(0.12)],startPoint:.topLeading,endPoint:.bottomTrailing)
            Hills().frame(height:210).opacity(0.38)
            VStack(spacing:16){
                Mark(size:58).shadow(color:blue.opacity(0.18),radius:12,y:6)
                Text(m.creating ? "创建加密数据库":"Cove").font(.system(size:28,weight:.bold,design:.rounded))
                if m.savingChanges {HStack{ProgressView().controlSize(.small);Text("已锁定 · 正在完成后台保存")}}
                if let url=m.file {
                    Label(url.lastPathComponent,systemImage:"lock.doc").font(.headline).lineLimit(1).truncationMode(.middle).help(url.path)
                    Text(url==Library.fallback ? "iCloud Drive  /  Cove":url.deletingLastPathComponent().path.replacingOccurrences(of:NSHomeDirectory(),with:"~")).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                    if !m.creating && m.touchEnabled {
                        Button{pw="";m.authenticateVault(enroll:false)}label:{
                            Label("使用 Touch ID 解锁",systemImage:"touchid").frame(maxWidth:.infinity)
                        }.controlSize(.large)
                    }
                    SecureField(m.creating ? "新主密码（至少 12 个字符）":"输入主密码",text:$pw).focused($typing).onSubmit{if !m.creating{unlock()}}
                    if m.creating {SecureField("再次输入",text:$repeatPW).onSubmit(unlock)}
                    Button(action:unlock){Text(m.creating ? "创建 KDBX 4.0":"解锁密码库").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).disabled(pw.isEmpty)
                } else {Text("选择已有的 KDBX 文件，或创建一个新库。").foregroundStyle(.secondary)}
                if m.file != nil && !m.creating && !m.touchEnabled {
                    Text("用主密码解锁后，可在左下角开启 Touch ID").font(.caption).foregroundStyle(.secondary)
                }
                if !m.problem.isEmpty {Text(m.problem).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)}
                HStack(spacing:24){
                    Button("选择其他库"){m.choose(false)}
                    Button("新建数据库"){m.choose(true)}
                }.buttonStyle(.link).controlSize(.regular)
                Text("在本机解锁  ·  \(idle) 分钟无操作后锁定").font(.caption).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(m.busy || m.savingChanges || m.mergeWriting)
                .padding(38).frame(width:426).background(card,in:RoundedRectangle(cornerRadius:24)).shadow(color:blue.opacity(0.12),radius:28,y:12)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }.onAppear{typing=true}
    }
}

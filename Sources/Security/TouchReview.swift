import SwiftUI
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// Display-only data. Never encode this type into the journal or send it over IPC.
struct TouchRequest {
    static let timeout:TimeInterval=300
    struct Field {
        let icon,label,value:String
        init(_ icon:String,_ label:String,_ value:String){self.icon=icon;self.label=label;self.value=value}
    }
    let title,symbol,subject:String
    var badge="",command=""
    var fields=[Field](),extra=[Field]()
    var details="",notice="",warning=""
    var canRemember=false
    // Opt in only for the signed, one-shot tool review, never a general unlock.
    var touchApprovesCommand=false
}

/// Every change of scope destroys the in-flight context. An async response
/// belongs only to the exact scan which initiated it, even after A → B → A.
@MainActor final class ReviewState:ObservableObject {
    @MainActor final class Scan {
        let context=LAContext()
        let scope:ApprovalScope
        init(_ scope:ApprovalScope){
            self.scope=scope
            context.localizedFallbackTitle=""
            context.touchIDAuthenticationAllowableReuseDuration=0
        }
    }
    var submitPIN:((Scan,String)->Void)?
    @Published var pinChecking=false
    @Published var pinError=""
    let initial:TouchRequest
    let locked:Bool
    @Published private(set) var request:TouchRequest
    @Published private(set) var preparing=false
    @Published private(set) var checkingTarget=false
    @Published private(set) var inspectFirst=false
    var offersDirectTouch:Bool {locked && initial.touchApprovesCommand && submitPIN==nil}
    var directTouch:Bool {offersDirectTouch && !inspectFirst}
    func setInspectFirst(_ value:Bool){
        guard offersDirectTouch,!ended,!paused,!preparing,!checkingTarget,scan != nil,inspectFirst != value else{return}
        // Changing what the finger authorizes must retire the old LAContext.
        invalidate()
        inspectFirst=value
        scan=Scan(.once)
    }
    var resetTarget:(()->Void)?
    @Published private(set) var scope=ApprovalScope.once
    @Published private(set) var scan:Scan?=Scan(.once)
    @Published private(set) var paused=false
    private(set) var ended=false
    var finish:((ApprovalScope?)->Void)?
    init(_ request:TouchRequest,locked:Bool=false){
        self.request=request;initial=request;self.locked=locked
    }
    func loading(_ attempt:Scan){
        guard locked,!paused,!ended,scan===attempt else{return}
        preparing=true
    }
    func prepared(_ details:TouchRequest,for attempt:Scan){
        guard locked,!paused,!ended,preparing,scan===attempt,scope == .once,
              attempt.scope == .once,!details.canRemember else{return}
        if directTouch {end(.once);return}
        invalidate()
        request=details;preparing=false;checkingTarget=true
    }
    func allowOnce(){
        guard locked,!ended,!paused,checkingTarget,scope == .once,scan==nil else{return}
        end(.once)
    }

    private func invalidate(){
        pinChecking=false;pinError=""
        let previous=scan
        scan=nil
        previous?.context.invalidate()
    }
    // Losing focus retires only this scan. Never reuse a context or its
    // eventual response after returning to the pending request.
    func pause(){
        guard !ended,!paused else{return}
        paused=true
        invalidate()
        if locked {
            preparing=false;checkingTarget=false;request=initial
            resetTarget?()
        }
    }
    func resumeOnce(){
        guard paused,!ended else{return}
        select(.once)
        resume()
    }
    func resume(){
        guard !ended,paused,scope == .once else{return}
        paused=false
        scan=Scan(.once)
    }
    func select(_ value:ApprovalScope){
        guard !locked,!ended,request.canRemember,scope != value else{return}
        invalidate()
        scope=value
        if value == .once && !paused{scan=Scan(.once)}
    }
    func confirm(_ selected:ApprovalScope){
        guard !locked,!ended,request.canRemember,scan==nil,selected==scope,selected != .once else{return}
        paused=false
        scan=Scan(selected)
    }
    func complete(_ attempt:Scan,verified:Bool){
        guard !locked,!ended,!paused,attempt===scan,scope==attempt.scope else{return}
        end(verified ? attempt.scope:nil)
    }
    func cancel(){end(nil)}
    private func end(_ result:ApprovalScope?){
        guard !ended else{return}
        ended=true
        invalidate()
        if locked {request=initial;checkingTarget=false;preparing=false;resetTarget=nil}
        submitPIN=nil
        let callback=finish
        finish=nil
        callback?(result)
    }
}

private struct TouchGlyph:NSViewRepresentable {
    let scan:ReviewState.Scan
    let attached:(ReviewState.Scan,LAAuthenticationView)->Void
    func makeNSView(context:Context)->LAAuthenticationView{
        let icon=LAAuthenticationView(context:scan.context,controlSize:.large)
        DispatchQueue.main.async{attached(scan,icon)}
        return icon
    }
    func updateNSView(_ view:LAAuthenticationView,context:Context){}
}

private struct ApprovalPIN:View {
    @ObservedObject var state:ReviewState
    let scan:ReviewState.Scan
    let title:String
    @State private var input=""
    @FocusState private var typing:Bool
    func submit(){
        guard !state.pinChecking,!input.isEmpty else{return}
        let value=input
        input=""
        state.submitPIN?(scan,value)
    }
    var body:some View{
        HStack(spacing:10){
            SecureField("输入本机 PIN",text:$input).focused($typing)
                .textFieldStyle(.roundedBorder).frame(width:155).onSubmit(submit)
            if state.pinChecking{ProgressView().controlSize(.small)}
            else if !state.pinError.isEmpty{Text(state.pinError).font(.callout).foregroundStyle(.orange)}
            Spacer()
            Button(title,action:submit).buttonStyle(.borderedProminent)
                .disabled(input.isEmpty || state.pinChecking)
        }.controlSize(.large)
        .onAppear{typing=true}
        .onDisappear{input=""}
    }
}

struct TouchReview:View{
    @ObservedObject var state:ReviewState
    let expires:Date?
    let later:(()->Void)?
    let attached:(ReviewState.Scan,LAAuthenticationView)->Void
    @State private var more=false
    private var data:TouchRequest{state.request}
    private var accent:Color{state.scope == .permanent ? .orange:.accentColor}
    private var scopeName:String{state.scope == .once ? "仅允许一次":state.scope == .session ? "允许至锁库":state.scope == .permanent ? "始终允许":"允许 "+state.scope.rawValue}

    private func item(_ field:TouchRequest.Field)->some View{
        HStack(alignment:.firstTextBaseline,spacing:10){
            Image(systemName:field.icon).frame(width:16).foregroundStyle(.secondary)
            Text(field.label).foregroundStyle(.secondary).frame(width:64,alignment:.leading)
            Text(verbatim:field.value).font(.system(size:12.5)).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
        }.font(.system(size:13))
    }
    private var header:some View{
        HStack(spacing:13){
            Image(systemName:data.symbol).font(.system(size:22,weight:.medium)).foregroundStyle(Color.accentColor)
                .frame(width:44,height:44).background(Color.accentColor.opacity(0.12),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4){
                Text(verbatim:data.title).font(.system(size:19,weight:.semibold))
                Text(verbatim:data.subject).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer()
            if let later{Button("稍后处理",action:later).help("收进 Cove 菜单栏，点击波浪图标找回")}
            if let expires{
                HStack(spacing:5){
                    Image(systemName:"clock")
                    Text(expires,style:.timer).monospacedDigit().fixedSize()
                }.font(.callout).foregroundStyle(.secondary).help("剩余授权时间，锁库时提前取消")
            }
            if !data.badge.isEmpty && data.badge != "未分类"{
                let tint:Color=data.badge=="生产环境" ? .orange:.accentColor
                Text(verbatim:data.badge).font(.system(size:12,weight:.medium)).foregroundStyle(tint)
                    .lineLimit(1).padding(.horizontal,9).padding(.vertical,5).background(tint.opacity(0.12),in:Capsule())
            }
        }.padding(.horizontal,24).padding(.top,22).padding(.bottom,17)
    }
    private var content:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:13){
                if !data.warning.isEmpty{Label(data.warning,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)}
                if !data.command.isEmpty{
                    HStack(alignment:.firstTextBaseline,spacing:10){
                        Text("$").foregroundStyle(Color(red:0.40,green:0.85,blue:0.72))
                        Text(verbatim:data.command).foregroundStyle(.white).textSelection(.enabled)
                            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                    }.font(.system(size:14,weight:.medium,design:.monospaced)).lineSpacing(4)
                        .padding(15).background(Color(red:0.075,green:0.10,blue:0.145),in:RoundedRectangle(cornerRadius:10))
                }
                ForEach(data.fields.indices,id:\.self){item(data.fields[$0])}
                if !data.details.isEmpty{
                    Text(verbatim:data.details).textSelection(.enabled).font(.system(size:12.5,design:.monospaced))
                        .lineSpacing(5).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                        .padding(14).background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                }
                if !data.extra.isEmpty{
                    DisclosureGroup("查看调用详情",isExpanded:$more){
                        VStack(spacing:12){ForEach(data.extra.indices,id:\.self){item(data.extra[$0])}}.padding(.top,10)
                    }.font(.callout).foregroundStyle(.secondary)
                }
            }.padding(.horizontal,24).padding(.bottom,14)
        }
    }
    private var footer:some View{
        VStack(alignment:.leading,spacing:11){
            if data.canRemember && !state.locked{
                Picker("授权范围",selection:Binding(get:{state.scope},set:state.select)){
                    Text("仅这一次").tag(ApprovalScope.once)
                    Text("15 分钟").tag(ApprovalScope.quarter)
                    Text("1 小时").tag(ApprovalScope.hour)
                    Text("至锁库").tag(ApprovalScope.session)
                    Text("始终允许").tag(ApprovalScope.permanent)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
            }
            if state.offersDirectTouch && !state.checkingTarget && !state.preparing && !state.paused{
                Toggle("先核对目标",isOn:Binding(get:{state.inspectFirst},set:state.setInspectFirst))
                    .toggleStyle(.checkbox).help("指纹验证后先显示账号和目标，点击「允许这一次」才执行。")
            }
            HStack(spacing:12){
                if state.preparing {
                    ProgressView().controlSize(.small).frame(width:44,height:44)
                }else if state.submitPIN != nil,state.scan != nil {
                    Image(systemName:"number.square").font(.system(size:29)).foregroundStyle(accent)
                }else if let scan=state.scan{
                    TouchGlyph(scan:scan,attached:attached).id(ObjectIdentifier(scan)).frame(width:44,height:44)
                        .accessibilityLabel(state.locked && !state.directTouch ? "Touch ID · 解锁本次请求":"Touch ID · "+scopeName)
                }
                VStack(alignment:.leading,spacing:4){
                    if state.paused{
                        Text("验证已暂停").font(.headline)
                    }else if state.preparing{
                        Text("正在核对账号和程序…").font(.headline)
                    }else if state.checkingTarget{
                        Text("只允许本次调用").font(.headline)
                    }else if state.directTouch{
                        Text("触碰 Touch ID 即允许这一次").font(.headline).foregroundStyle(accent)
                    }else if state.locked{
                        Text(state.submitPIN==nil ? "触碰 Touch ID 解锁本次请求":"使用 PIN 解锁本次请求").font(.headline).foregroundStyle(accent)
                    }else if state.scan != nil{
                        Text((state.submitPIN==nil ? "触碰 Touch ID · ":"PIN · ")+scopeName).font(.headline).foregroundStyle(accent)
                    }
                    Text(state.locked && !state.checkingTarget && !state.directTouch ? "验证后先显示账号和目标，确认后才执行。" : state.scope == .once ? data.notice:
                            (state.scope == .permanent ? "以后解锁后相同命令仍可免确认。":"锁库时授权提前失效。")+"输入和文件内容可能变化。")
                        .fixedSize(horizontal:false,vertical:true).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                Button("拒绝"){state.cancel()}.keyboardShortcut(.cancelAction)
                if state.paused && state.scope == .once{
                    Button("继续验证"){state.resume()}.buttonStyle(.borderedProminent)
                }else if state.checkingTarget{
                    Button("允许这一次"){state.allowOnce()}.buttonStyle(.borderedProminent)
                }else if state.scan==nil && state.scope != .once{
                    let selected=state.scope
                    Button(scopeName+"并验证"){state.confirm(selected)}.buttonStyle(.borderedProminent).tint(accent)
                }
            }.controlSize(.large).frame(minHeight:49)
            if let scan=state.scan,state.submitPIN != nil,!state.preparing,!state.paused {
                ApprovalPIN(state:state,scan:scan,title:state.locked ? "解锁并核对":scopeName)
                    .id(ObjectIdentifier(scan))
            }
        }.padding(.horizontal,24).padding(.vertical,16)
    }
    var body:some View{
        VStack(spacing:0){
            if expires==nil && state.paused {
                Spacer()
                Image(systemName:"lock.shield").font(.system(size:34,weight:.medium)).foregroundStyle(Color.accentColor)
                Text("Cove · 命令等待审批").font(.title2.bold()).padding(.vertical,10)
                Text("请求已保留，点击后重新核对本次调用。").foregroundStyle(.secondary)
                HStack(spacing:12){
                    Button("拒绝"){state.cancel()}.keyboardShortcut(.cancelAction)
                    if let later{Button("稍后处理",action:later)}
                    Button("查看请求"){state.resumeOnce()}.buttonStyle(.borderedProminent)
                }.controlSize(.large).padding(.top,20)
                Spacer()
            }else{
                header;content.id(state.checkingTarget);Divider();footer
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Color(nsColor:.windowBackgroundColor))
    }
}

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
    let request:TouchRequest
    @Published private(set) var scope=ApprovalScope.once
    @Published private(set) var scan:Scan?=Scan(.once)
    @Published private(set) var paused=false
    private(set) var ended=false
    var finish:((ApprovalScope?)->Void)?
    init(_ request:TouchRequest){self.request=request}

    private func invalidate(){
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
    }
    func resume(){
        guard !ended,paused,scope == .once else{return}
        paused=false
        scan=Scan(.once)
    }
    func select(_ value:ApprovalScope){
        guard !ended,request.canRemember,scope != value else{return}
        invalidate()
        scope=value
        if value == .once && !paused{scan=Scan(.once)}
    }
    func confirm(_ selected:ApprovalScope){
        guard !ended,request.canRemember,scan==nil,selected==scope,selected != .once else{return}
        paused=false
        scan=Scan(selected)
    }
    func complete(_ attempt:Scan,verified:Bool){
        guard !ended,!paused,attempt===scan,scope==attempt.scope else{return}
        end(verified ? attempt.scope:nil)
    }
    func cancel(){end(nil)}
    private func end(_ result:ApprovalScope?){
        guard !ended else{return}
        ended=true
        invalidate()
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

struct TouchReview:View{
    @ObservedObject var state:ReviewState
    let expires:Date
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
            HStack(spacing:5){
                Image(systemName:"clock")
                Text(expires,style:.timer).monospacedDigit().fixedSize()
            }.font(.callout).foregroundStyle(.secondary).help("剩余授权时间，锁库时提前取消")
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
            if data.canRemember{
                Picker("授权范围",selection:Binding(get:{state.scope},set:state.select)){
                    Text("仅这一次").tag(ApprovalScope.once)
                    Text("15 分钟").tag(ApprovalScope.quarter)
                    Text("1 小时").tag(ApprovalScope.hour)
                    Text("至锁库").tag(ApprovalScope.session)
                    Text("始终允许").tag(ApprovalScope.permanent)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
            }
            HStack(spacing:12){
                if let scan=state.scan{
                    TouchGlyph(scan:scan,attached:attached).id(ObjectIdentifier(scan)).frame(width:44,height:44)
                        .accessibilityLabel("Touch ID · "+scopeName)
                }
                VStack(alignment:.leading,spacing:4){
                    if state.paused{
                        Text("指纹验证已暂停").font(.headline)
                    }else if state.scan != nil{
                        Text("触碰 Touch ID · "+scopeName).font(.headline).foregroundStyle(accent)
                    }
                    Text(state.scope == .once ? data.notice:
                            (state.scope == .permanent ? "以后解锁后相同命令仍可免确认。":"锁库时授权提前失效。")+"输入和文件内容可能变化。")
                        .fixedSize(horizontal:false,vertical:true).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                Button("拒绝"){state.cancel()}.keyboardShortcut(.cancelAction)
                if state.paused && state.scope == .once{
                    Button("继续验证"){state.resume()}.buttonStyle(.borderedProminent)
                }else if state.scan==nil && state.scope != .once{
                    let selected=state.scope
                    Button(scopeName+"并验证"){state.confirm(selected)}.buttonStyle(.borderedProminent).tint(accent)
                }
            }.controlSize(.large).frame(minHeight:49)
        }.padding(.horizontal,24).padding(.vertical,16)
    }
    var body:some View{
        VStack(spacing:0){header;content;Divider();footer}
            .background(Color(nsColor:.windowBackgroundColor))
    }
}

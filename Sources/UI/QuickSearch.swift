import SwiftUI

import Carbon.HIToolbox
private final class SearchWindow:NSPanel{
    override var canBecomeKey:Bool{true}
    override func resignKey(){super.resignKey();orderOut(nil);contentView=nil}
    override func sendEvent(_ event:NSEvent){
        if event.type == .keyDown && [125,126].contains(event.keyCode),
           (firstResponder as? NSTextView)?.hasMarkedText() != true{
            NotificationCenter.default.post(name:.init("CoveQuickMove"),object:self,userInfo:["delta":event.keyCode==125 ? 1:-1])
            return
        }
        super.sendEvent(event)
    }
    override func cancelOperation(_ sender:Any?){orderOut(nil);contentView=nil}
}
@MainActor final class QuickAccess{
    static let shared=QuickAccess()
    private var key:EventHotKeyRef?
    private var handler:EventHandlerRef?
    private weak var library:Library?
    var showMain:()->Void={}
    func install(_ m:Library,open:@escaping ()->Void){
        library=m;showMain=open
        guard key==nil else{return}
        var spec=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        if handler==nil{
            let status=InstallEventHandler(GetApplicationEventTarget(),{_,event,_ in
                var id=EventHotKeyID()
                guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&id)==noErr,
                      id.signature==0x434F5645,id.id==47 else{return OSStatus(eventNotHandledErr)}
                Task{@MainActor in QuickAccess.shared.toggle()}
                return noErr
            },1,&spec,nil,&handler)
            guard status==noErr else{return}
        }
        let id=EventHotKeyID(signature:0x434F5645,id:47)
        m.hotkeyOK=RegisterEventHotKey(UInt32(kVK_Space),UInt32(cmdKey|shiftKey),id,GetApplicationEventTarget(),0,&key)==noErr
    }
    func toggle(){
        guard let m=library else{return}
        if let panel=m.reviewPanel{panel.reveal();return}
        if m.quickWindow?.isVisible==true{m.dismissQuick?();return}
        guard m.opened else{
            m.quickOnUnlock=true;m.windowPresented();showMain()
            if m.takeWindowUnlock(foreground:NSApp.isActive && NSApp.modalWindow==nil){m.authenticateVault(enroll:false)}
            return
        }
        guard m.canQuick else{showMain();return}
        let panel=SearchWindow(contentRect:NSRect(x:0,y:0,width:566,height:434),styleMask:[.nonactivatingPanel,.fullSizeContentView,.titled],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false;panel.titleVisibility = .hidden;panel.titlebarAppearsTransparent=true
        panel.level = .floating;panel.sharingType = .none
        panel.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        panel.contentView=NSHostingView(rootView:QuickSearch(m:m).ignoresSafeArea().frame(width:566,height:434).tint(blue))
        panel.setContentSize(NSSize(width:566,height:434))
        m.quickWindow=panel
        m.dismissQuick={ [weak panel,weak m] in panel?.cancelOperation(nil);m?.quickWindow=nil }
        panel.center();panel.makeKeyAndOrderFront(nil)
    }
}
extension Library{
    var canQuick:Bool{
        canMerge && !stale && !showWorkspace && !managingApprovals && !managingBackups && !duplicatesOpen && !batchOpen && NSApp.modalWindow==nil
    }
}
private struct QuickKey:Equatable{let text:String,version:ObjectIdentifier}
struct QuickSearch:View{
    @ObservedObject var m:Library
    @State private var text=""
    @State private var ids=[String]()
    @State private var index=0
    @State private var readyFor:String?
    @FocusState private var focused:Bool
    private var matches:[Row]{ids.compactMap{m.activeRow($0)}}
    private var current:Row?{matches.indices.contains(index) ? matches[index]:nil}
    private func open(_ row:Row){
        guard readyFor==text,m.canQuick,m.activeRow(row.id)==row else{return}
        m.dismissQuick?();m.visit(row.id);QuickAccess.shared.showMain()
    }
    private func copy(_ row:Row){
        guard readyFor==text,m.canQuick,m.activeRow(row.id)==row,!row.expired,row.kind=="登录",let secret=m.resolved(row),!secret.isEmpty else{return}
        m.dismissQuick?();m.copy(secret,from:row.id)
    }
    var body:some View{
        VStack(spacing:0){
            HStack(spacing:12){
                Mark(size:32)
                TextField("搜索名称、账号、主机或别名",text:$text).font(.system(size:18)).textFieldStyle(.plain)
                    .focused($focused).onSubmit{if let current{open(current)}}
                    .onExitCommand{m.dismissQuick?()}
                Button("关闭"){m.dismissQuick?()}.buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(17)
            Divider()
            ScrollViewReader{reader in
                ScrollView{
                    LazyVStack(spacing:3){
                        ForEach(Array(matches.enumerated()),id:\.element.id){i,row in
                            Button{open(row)}label:{
                                HStack(spacing:11){
                                    Badge(row:row,size:32)
                                    VStack(alignment:.leading,spacing:4){
                                        Text(row.label).fontWeight(.medium)
                                        Text(row.kind=="登录" ? m.account(row)+"  ·  "+row.host:row.kind).font(.callout).foregroundStyle(.secondary)
                                    }.lineLimit(1)
                                    Spacer()
                                    if index==i{Image(systemName:"return").foregroundStyle(.secondary)}
                                }.padding(.horizontal,12).frame(height:51).contentShape(Rectangle())
                            }.buttonStyle(.plain).modifier(RowSurface(selected:i==index)).id(i)
                        }
                        if ids.isEmpty && readyFor==text{Text("没有匹配条目").foregroundStyle(.secondary).padding(.top,80)}
                    }.padding(9)
                }.onChange(of:index){_,i in reader.scrollTo(i)}
            }
            Divider()
            HStack{
                Text("↑ ↓ 选择   ↩ 打开详情").foregroundStyle(.secondary)
                Spacer()
                if let row=current,row.kind=="登录",!row.expired{
                    if let url=URL(string:row.url),httpsOrigin(row.url) != nil{
                        Button("打开网站"){
                            guard readyFor==text,m.canQuick,m.activeRow(row.id)==row else{return}
                            m.dismissQuick?();m.recordUse(row.id);NSWorkspace.shared.open(url)
                        }
                    }
                    Button("复制密码"){copy(row)}.keyboardShortcut("c",modifiers:[.command,.option]).disabled(m.resolved(row)?.isEmpty != false)
                }
            }.padding(.horizontal,16).frame(height:48)
        }.background(Color(nsColor:.windowBackgroundColor))
        .onAppear{focused=true}
        .onReceive(NotificationCenter.default.publisher(for:.init("CoveQuickMove"))){note in
            if let delta=note.userInfo?["delta"] as? Int{index=max(0,min(ids.count-1,index+delta))}
        }
        .onKeyPress(.downArrow){index=min(max(0,ids.count-1),index+1);return .handled}
        .onKeyPress(.upArrow){index=max(0,index-1);return .handled}
        .onChange(of:m.canQuick){_,ok in if !ok{m.dismissQuick?()}}
        .task(id:QuickKey(text:text,version:ObjectIdentifier(m.listCache))){
            readyFor=nil;ids=[];index=0
            let cache=m.listCache,rows=m.rows,groups=m.groups,q=text,existing=cache.index
            if q.isEmpty{ids=Array(rows.lazy.filter{!$0.bin}.prefix(30).map{$0.id});readyFor=q;return}
            let work=Task.detached(priority:.userInitiated){()->(LookupIndex,[String])? in
                guard let index=existing ?? LookupIndex(rows,groups) else{return nil}
                let result=index.indices(q).lazy.map{rows[$0]}.filter{!$0.bin}.prefix(50).map{$0.id}
                return (index,Array(result))
            }
            let output=await withTaskCancellationHandler(operation:{await work.value},onCancel:{work.cancel()})
            guard !Task.isCancelled,m.opened,m.listCache===cache,let (index,results)=output else{return}
            cache.index=index;ids=results;readyFor=q
        }
    }
}

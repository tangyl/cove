import SwiftUI

// The picker gets only display metadata. The native bridge retains credentials.
struct FillOption:Identifiable {
    let id:String
    let account,title:String
    let pattern:String?
    var label:String{account.isEmpty ? title:account}
    // Count all usable matches, including wildcard alternatives.
    static func directID(_ options:[Self])->String?{
        guard options.count==1,let only=options.first,only.pattern==nil else{return nil}
        return only.id
    }
    static func options(_ rows:[Row],all:[Row],origin:String)->[Self]{
        var exact=[Self](),wildcards=[Self]()
        for row in rows {
            guard BrowserPolicy.matches(row,origin),BrowserPolicy.source(row,all)?.secret.isEmpty==false,
                  let user=BrowserPolicy.account(row,all) else{continue}
            let direct=BrowserPolicy.exact(row,origin)
            let pattern=direct ? nil:row.loginDomains?.match(String(origin.dropFirst(8)))
            let option=Self(id:row.id,account:Caller.safe(user),title:Caller.safe(row.label),pattern:pattern)
            if direct{exact.append(option)}else if pattern != nil{wildcards.append(option)}
        }
        return exact+wildcards
    }
}

struct FillPicker:View {
    let origin,vault:String
    let options:[FillOption]
    let finish:(String?)->Void
    @Environment(\.colorScheme) private var scheme
    @State private var chosen:String?
    @State private var query=""
    @State private var hover:String?
    var accent:Color{scheme == .dark ? Color(red:0.32,green:0.86,blue:0.74):Color(red:0.01,green:0.43,blue:0.38)}
    var filtered:[FillOption]{
        query.isEmpty ? options:options.filter{($0.account+" "+$0.title+" "+($0.pattern ?? "")).localizedCaseInsensitiveContains(query)}
    }
    var selected:FillOption?{
        let list=filtered
        return list.first{$0.id==chosen} ?? list.first
    }
    func item(_ option:FillOption,active:Bool)->some View{
        let detail=option.account.isEmpty || option.title==option.account ? (option.pattern == nil ? "网站登录":"共享账号"):option.title
        return Button{chosen=option.id}label:{
            HStack(spacing:12){
                ZStack{
                    Circle().fill(active ? accent.opacity(0.15):Color.secondary.opacity(0.12))
                    Text(verbatim:String(option.label.prefix(1)).uppercased()).font(.system(size:16,weight:.semibold)).foregroundStyle(active ? accent:Color.secondary)
                }.frame(width:36,height:36)
                VStack(alignment:.leading,spacing:4){
                    Text(verbatim:option.label).font(.system(size:14,weight:.semibold)).truncationMode(.middle)
                    Text(verbatim:detail).font(.system(size:12)).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer(minLength:4)
                if option.pattern != nil{
                    Text("泛域名").font(.system(size:10,weight:.semibold)).foregroundStyle(accent)
                        .padding(.horizontal,6).padding(.vertical,3).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:5))
                }
                Image(systemName:active ? "checkmark.circle.fill":"circle").font(.system(size:17))
                    .foregroundStyle(active ? accent:Color.secondary.opacity(0.45))
            }.padding(.horizontal,13).frame(height:62)
                .background(active ? accent.opacity(0.09):Color.secondary.opacity(hover==option.id ? 0.11:0.045),in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(active ? accent.opacity(0.65):Color.secondary.opacity(0.12)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover{hover=$0 ? option.id:nil}
        .accessibilityAddTraits(active ? .isSelected:[])
        .help(option.label+"\n"+detail+(option.pattern.map{"\n"+$0} ?? ""))
    }
    var body:some View{
        let list=filtered,selection=selected
        VStack(alignment:.leading,spacing:0){
            HStack(spacing:11){
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:38,height:38)
                VStack(alignment:.leading,spacing:3){
                    Text("填充登录信息").font(.system(size:18,weight:.semibold))
                    Text(verbatim:vault).font(.system(size:11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Label("已验证",systemImage:"touchid").font(.system(size:12,weight:.medium)).foregroundStyle(accent)
            }.padding(.bottom,17)
            HStack(alignment:.firstTextBaseline,spacing:8){
                Image(systemName:"lock.fill").font(.system(size:12)).foregroundStyle(accent)
                Text(verbatim:origin).font(.system(size:14,weight:.medium)).fixedSize(horizontal:false,vertical:true)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,16)
            if options.count>4{
                HStack{
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索账号或名称",text:Binding(get:{query},set:{query=$0;chosen=nil})).textFieldStyle(.plain)
                    if !query.isEmpty{Button{query=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain)}
                }.padding(9).background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:8)).padding(.bottom,10)
            }
            ScrollView{
                LazyVStack(spacing:8){
                    ForEach(list){option in item(option,active:option.id==selection?.id)}
                    if list.isEmpty{Text("没有匹配的账号").foregroundStyle(.secondary).padding(.top,25)}
                }.padding(1).id(query)
            }.frame(height:CGFloat(min(4,options.count)*70-6))
            VStack(alignment:.leading,spacing:6){
                if let pattern=selection?.pattern{
                    Label("匹配 "+pattern,systemImage:"network").fontWeight(.medium).foregroundStyle(accent).fixedSize(horizontal:false,vertical:true)
                    Text("请核对这个子域名，网站能读取填入的密码。")
                }else{
                    if options.contains(where:{$0.pattern != nil}){
                        Label(selection==nil ? "请选择账号":"网址精确匹配",systemImage:"link").fontWeight(.medium).foregroundStyle(accent)
                    }
                    Text("网站能读取填入的密码。Cove 不会自动提交。")
                }
            }.font(.system(size:12)).foregroundStyle(.secondary)
                .frame(minHeight:options.contains(where:{$0.pattern != nil}) ? 39:nil,alignment:.leading)
                .padding(.vertical,15)
            Divider()
            HStack(spacing:12){
                if options.count>1{Text("\(list.count) 个账号").font(.callout).foregroundStyle(.secondary)}
                Spacer()
                Button("取消"){finish(nil)}.keyboardShortcut(.cancelAction).controlSize(.large)
                Button{if let selection{finish(selection.id)}}label:{
                    Text("填充一次").fontWeight(.medium).foregroundStyle(.white).frame(width:106,height:32)
                        .background(Color(red:0.015,green:0.44,blue:0.38),in:RoundedRectangle(cornerRadius:8))
                }.buttonStyle(.plain).disabled(selection==nil).opacity(selection==nil ? 0.4:1)
            }.padding(.top,15)
        }.padding(.horizontal,22).padding(.vertical,19).frame(width:460)
            .background(Color(nsColor:.windowBackgroundColor))
    }
}

@MainActor final class FillPanel:NSPanel {
    override func cancelOperation(_ sender:Any?){if NSApp.modalWindow===self{NSApp.abortModal()}}
    func present(origin:String,vault:String,options:[FillOption])->String?{
        guard !options.isEmpty else{return nil}
        var answer:String?
        let picker=FillPicker(origin:origin,vault:vault,options:options){[weak self] id in
            guard let self,NSApp.modalWindow===self else{return}
            answer=id
            NSApp.stopModal(withCode:id==nil ? .cancel:.OK)
        }
        title="Cove · 填充登录信息";titleVisibility = .hidden;titlebarAppearsTransparent=true
        isReleasedWhenClosed=false;sharingType = .none
        let host=NSHostingView(rootView:picker.ignoresSafeArea().fixedSize())
        host.sizingOptions=[.preferredContentSize,.minSize,.maxSize]
        contentView=host
        setContentSize(host.fittingSize)
        center()
        let deadline=Timer(timeInterval:90,repeats:false){[weak self] _ in
            Task{@MainActor in self?.cancelOperation(nil)}
        }
        RunLoop.main.add(deadline,forMode:.modalPanel)
        defer{deadline.invalidate();orderOut(nil);contentView=nil}
        NSApp.activate(ignoringOtherApps:true)
        return NSApp.runModal(for:self) == .OK ? answer:nil
    }
}

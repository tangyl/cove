import SwiftUI

struct Browser:View {
    @ObservedObject var m:Library
    @FocusState var searching:Bool
    @State var batchConfirm=false
    @State var pending=Set<String>()
    @State private var scrollPosition=ScrollPosition(edge:.top)
    @AppStorage("compactList") private var compact=false
    private var searchPrompt:String{
        switch m.scope{
        case "files":return "搜索文件名、标题、标签"
        case "api":return "搜索服务商、账号、环境、别名"
        case "notes":return "搜索标题和未保护的正文"
        case "kube":return "搜索上下文、集群、身份、命名空间"
        case "server":return "搜索主机、账号、环境"
        default:return "搜索名称、账号、网址"
        }
    }
    private var searchBox:some View{
        HStack(spacing:8){
            Image(systemName:"magnifyingglass").foregroundStyle(searching ? blue:Color.secondary)
            TextField(searchPrompt,text:Binding(get:{m.query},set:m.typeQuery)).textFieldStyle(.plain).focused($searching)
                .onExitCommand{if !m.query.isEmpty{m.query=""}else{searching=false}}
            if m.lookingUp{ProgressView().controlSize(.small)}else if m.query.isEmpty {
                Text("⌘F").font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal,5).padding(.vertical,2).background(card,in:RoundedRectangle(cornerRadius:4))
            }else{
                Button{m.query="";searching=true}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain)
                    .foregroundStyle(.secondary).help("清除搜索  Esc").accessibilityLabel("清除搜索")
            }
        }.padding(.horizontal,11).frame(height:36)
            .background(searching ? card:subtle,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(searching ? blue.opacity(0.8):Color.primary.opacity(0.045),lineWidth:searching ? 1.5:1))
    }
    private func toolbar(_ count:Int)->some View{
        HStack(spacing:7){
            Text(m.title).font(.system(size:17,weight:.semibold)).lineLimit(1).truncationMode(.middle).help(m.title)
            Text(m.grouped ? "\(count) 组":"\(count) 项").font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength:2)
            if m.scope != "bin"{
                Button{searching=false;m.selecting.toggle();m.clearMarks()}label:{
                    Image(systemName:m.selecting ? "xmark":"checklist")
                }.buttonStyle(CoveIcon(active:m.selecting)).help(m.selecting ? "退出批量操作":"批量操作")
                    .accessibilityLabel(m.selecting ? "退出批量操作":"批量操作")
            }
            Button{m.newRow()}label:{Image(systemName:["files","kube"].contains(m.scope) ? "square.and.arrow.down":"plus")}
                .buttonStyle(CoveIcon(active:true)).help(m.scope=="kube" ? "导入 kubeconfig  ⌘N":m.scope=="files" ? "导入文件  ⌘N":"新建条目  ⌘N")
                .accessibilityLabel(m.scope=="kube" ? "导入 kubeconfig":m.scope=="files" ? "导入文件":"新建条目")
        }.frame(height:42)
    }
    var body:some View{
        let buckets=m.buckets
        let results=m.visible
        let current=m.selected?.id
        VStack(spacing:10){
            toolbar(m.grouped ? buckets.count:results.count).padding(.horizontal,16).padding(.top,10)
            searchBox.padding(.horizontal,14)
            if m.scope=="files" {
                PackageDrop(m:m,row:nil).padding(.horizontal,16)
            }
            if m.locatedOrigin != nil {
                Text(results.isEmpty ? "此网站没有匹配的有效登录" : "此网站匹配 \(results.count) 个账号 · 选中后可编辑")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal,18)
            }
            if m.grouped {
                HStack{
                    if m.scope=="server" {
                        Picker("服务器分组",selection:$m.byMachine){
                            Text("按机器").tag(true);Text("按环境").tag(false)
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:160)
                    }else{
                        Text((m.bucketOrder.isEmpty ? "按条目数排列 · ":"保持当前顺序 · ")+String(m.filtered.count)+" 项")
                    }
                    Spacer()
                    Button(m.collapsed.isEmpty ? "全部收起":"全部展开"){m.collapsed=m.collapsed.isEmpty ? Set(buckets.map{$0.id}):[];m.clearMarks()}.buttonStyle(.link)
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,18)
            }
            if m.selecting{
                HStack {
                    Button(!results.isEmpty && m.marked.count==results.count ? "取消全选":"全选"){
                        searching=false;m.toggleAll()
                    }.buttonStyle(.link).disabled(results.isEmpty).help("仅选择当前结果，不含收起的分组")
                    Text("已选 "+String(m.marked.count)+" 项").font(.caption)
                    Spacer()
                    Button("整理…"){m.batchOpen=true}.disabled(m.marked.isEmpty || m.stale)
                    Button{pending=m.marked;batchConfirm=true}label:{Image(systemName:"trash")}.help("移入回收站").accessibilityLabel("移入回收站").disabled(m.marked.isEmpty || m.stale)
                }.padding(.horizontal,16)
                .sheet(isPresented:$m.batchOpen){BatchPanel(m:m,ids:m.marked)}
                .confirmationDialog("确认移入回收站？",isPresented:$batchConfirm){
                    Button("移动 "+String(pending.count)+" 项",role:.destructive){m.confirmTrash(pending)}
                }message:{Text("所选记录将一起移入回收站，7 秒内可整批撤销。")}
            }
            ScrollViewReader{scroll in
                ScrollView{
                    LazyVStack(spacing:compact ? 1:3){
                        ForEach(buckets){b in
                            if m.grouped {heading(b)}
                            if !m.grouped || !m.collapsed.contains(b.id) {
                                ForEach(b.rows){r in cell(r,current)}
                            }
                        }
                    }.padding(.horizontal,9).padding(.vertical,2)
                }.scrollPosition($scrollPosition)
                .onScrollGeometryChange(for:CGFloat.self){max(0,$0.contentOffset.y)}action:{_,y in m.listOffset=y}
                .onChange(of:current){_,id in if let id{scroll.scrollTo(id)}}
                .onChange(of:m.scrollRevision){_,_ in scrollPosition.scrollTo(y:m.restoreOffset)}
            }
            Divider()
            keyboardHints
        }.onChange(of:m.focus){_,_ in m.filter("all");searching=true}

    }
    func heading(_ b:Bucket)->some View{
        let name=b.id.isEmpty ? (m.scope=="domain" ? "无网址":"无账号"):b.id
        return Button{
            if !m.collapsed.insert(b.id).inserted{m.collapsed.remove(b.id)}
            else {m.marked.subtract(b.rows.map{$0.id});m.rangeAnchor=nil}
        }label:{
            HStack(spacing:7){
                Image(systemName:m.collapsed.contains(b.id) ? "chevron.right":"chevron.down").font(.caption2).frame(width:10)
                if m.scope=="server" && m.byMachine {Image(systemName:"server.rack")}
                else if m.scope=="server"{Circle().fill(ServerInfo(environment:name).tint).frame(width:7,height:7)}
                Text(name).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer();Text(String(b.rows.count)).font(.caption.bold())
            }.padding(9).foregroundStyle(blue).background(blue.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
        }.buttonStyle(.plain).help(name)
    }
    func subtitle(_ r:Row)->String{
        if let origin=m.locatedOrigin {
            let rule=BrowserPolicy.exact(r,origin) ? "精确匹配":(r.loginDomains?.match(String(origin.dropFirst(8))) ?? "泛域名")
            return [m.account(r),rule].filter{!$0.isEmpty}.joined(separator:" · ")
        }
        if let s=r.server,m.scope=="server",m.byMachine{return s.transport+" · "+String(s.port)+" · "+s.environment+(r.label==s.address ? "":" · "+r.label)}
        if let s=r.server{return s.transport+" · "+s.endpoint+" · "+m.account(r)}
        if r.isolated==true{return "已隔离 · 文件包信息异常"}
        if let k=r.kube{return (k.preferred ? "默认 · ":"")+k.identity+" · "+k.namespace}
        if r.isFile{return r.guarded==true ? "受保护 · 文件包":r.packageSummary}
        if r.isNote{return r.protectedNote ? "受保护 · 加密笔记":"加密笔记"}
        if m.scope=="account"{return r.host.isEmpty ? r.url:r.host}
        if m.scope=="domain"{return [m.account(r),r.host].filter{!$0.isEmpty}.joined(separator:" · ")}
        if r.kind=="API Key"{return [r.api.serviceName,r.api.environment,r.tool?.alias ?? r.api.account].filter{!$0.isEmpty}.joined(separator:" · ")}
        if let rule=r.tool{return rule.alias}
        return r.user.isEmpty ? (r.host.isEmpty ? r.kind:r.host):m.account(r)
    }
    func cell(_ r:Row,_ current:String?)->some View{
        let selected=current==r.id
        let marked=m.marked.contains(r.id)
        return Button{
            let flags=NSEvent.modifierFlags
            searching=false
            m.pick(r.id,range:flags.contains(.shift),command:flags.contains(.command))
        }label:{
            HStack(spacing:compact ? 9:11){
                if m.selecting{Image(systemName:marked ? "checkmark.circle.fill":"circle").foregroundStyle(marked ? blue:Color.secondary)}
                Badge(row:r,size:compact ? 30:37)
                VStack(alignment:.leading,spacing:compact ? 2:4){
                    Text(m.scope=="server" && m.byMachine && !r.user.isEmpty ? m.account(r):r.label)
                        .font(.system(size:compact ? 13:14,weight:selected ? .semibold:.medium))
                    Text(subtitle(r)).font(.system(size:compact ? 11:12))
                        .foregroundStyle(selected ? Color.primary.opacity(0.72):Color.secondary).truncationMode(.middle)
                }.lineLimit(1)
                Spacer(minLength:2)
                if let warning=m.activity.warning(r){Image(systemName:"bell.badge.fill").foregroundStyle(.orange).help(warning)}
                if r.pinned==true{Image(systemName:"pin.fill").foregroundStyle(blue)}
                if r.star{Image(systemName:"star.fill").foregroundStyle(.orange).font(.caption)}
            }.padding(.horizontal,11).frame(maxWidth:.infinity,minHeight:compact ? 44:57,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .modifier(RowSurface(selected:selected,marked:marked))
            .overlay(alignment:.leading){if selected{Capsule().fill(blue).frame(width:3,height:compact ? 20:26)}}
            .id(r.id)
    }
    @ViewBuilder private var keyboardHints:some View{
        HStack{
            if m.selecting {Text("点按勾选");Spacer();Text("⇧ 点按连续选择")}
            else if m.scope=="bin"{Text("↑ ↓ 选择");Spacer();Text("在详情中恢复条目")}
            else if m.scope=="files"{Text("⌘N 导入文件");Spacer();Text("随密码库同步")}
            else if m.scope=="kube" || m.selected?.isKube==true{Text("⌘N 导入配置");Spacer();Text("⌘C 复制示例命令")}
            else if m.scope=="notes"{Text("⌘N 新建笔记");Spacer();Text("⌘F 搜索全部")}
            else if let row=m.selected,!row.isNote,!row.isFile{
                Text("↑ ↓ 选择")
                Spacer()
                if row.kind=="API Key"{
                    if row.api.custom && row.api.onlySecret==nil{Text("在详情中逐项复制密钥")}
                    else{Text("⌘C 密钥");Spacer();Text(row.api.pair ? "⇧⌘C ID":"⇧⌘C 变量名")}
                }else{
                    Text(row.kind=="SSH 密钥" ? "⌘C 私钥":"⌘C 密码")
                    Spacer()
                    Text("⇧⌘C 账号")
                }
            }else{Text("↑ ↓ 选择");Spacer();Text("⌘F 搜索全部")}
        }.font(.system(size:11)).foregroundStyle(.secondary).padding(.horizontal,16).padding(.bottom,12)
    }
}

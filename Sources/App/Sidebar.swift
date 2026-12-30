import SwiftUI

struct Sidebar:View {
    @AppStorage("rememberRecent") private var recent=false
    @State private var touchOptions=false
    @ObservedObject var m:Library
    func nav(_ key:String,_ name:String,_ icon:String,_ count:Int?=nil)->some View {
        let selected=m.scope==key
        return Button{m.filter(key)}label:{
            HStack(spacing:9){
                Image(systemName:icon).symbolVariant(selected ? .fill:.none)
                    .foregroundStyle(selected ? blue: key=="due" ? Color.orange:Color.primary.opacity(0.68)).frame(width:18)
                Text(name).fontWeight(selected ? .semibold:.regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:2)
                if let count{
                    Text(String(count)).font(.system(size:11,weight:.medium)).monospacedDigit()
                        .foregroundStyle(selected ? blue:Color.secondary)
                }
            }.padding(.horizontal,10).frame(height:32).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(selected ? blue:Color.primary)
            .modifier(RowSurface(selected:selected,corner:8)).help(name)
    }
    private func sectionTitle(_ name:String)->some View{
        Text(name).font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
            .padding(.leading,10).padding(.top,13).padding(.bottom,4)
    }
    var body:some View {
        let counts=m.summary
        VStack(alignment:.leading,spacing:0){
            HStack(spacing:7){
                Mark(size:30)
                Text("Cove").font(.system(size:20,weight:.bold,design:.rounded)).fixedSize()
                Spacer(minLength:0)
                HStack(spacing:0){
                    Button{m.navigate(forward:false)}label:{Image(systemName:"chevron.left")}.disabled(m.past.isEmpty || !m.canMerge).help("后退  ⌘[").accessibilityLabel("后退")
                    Button{m.navigate(forward:true)}label:{Image(systemName:"chevron.right")}.disabled(m.future.isEmpty || !m.canMerge).help("前进  ⌘]").accessibilityLabel("前进")
                }.buttonStyle(CoveIcon())
            }.padding(.horizontal,9).frame(height:64)
            ScrollView{
                LazyVStack(alignment:.leading,spacing:2){
                    nav("all","全部条目","square.grid.2x2",counts.total)
                    nav("star","个人收藏","star",counts.stars)
                    if recent{nav("recent","最近使用","clock")}
                    if counts.due>0 || m.scope=="due"{nav("due","凭据提醒","bell.badge",counts.due)}
                    sectionTitle("分类")
                    nav("web","网站登录","globe",counts.kinds["登录",default:0])
                    nav("link","关联账号","link",counts.linked)
                    nav("server","服务器","server.rack",counts.kinds["服务器",default:0])
                    nav("ssh","SSH 密钥","terminal",counts.kinds["SSH 密钥",default:0])
                    nav("kube","Kubernetes","hexagon",counts.kinds["Kubernetes",default:0])
                    nav("api","API Key 与云凭据","key",counts.kinds["API Key",default:0])
                    nav("files","文件包","folder",counts.kinds["文件",default:0])
                    nav("notes","加密笔记","note.text",counts.kinds["安全笔记",default:0])
                    sectionTitle("登录视图")
                    nav("domain","按主域名","network")
                    nav("account","按账号名","person.crop.circle")
                    Button{m.duplicatesOpen=true}label:{Label("重复登录",systemImage:"square.on.square").padding(.horizontal,11).frame(height:30)}
                        .buttonStyle(.plain).disabled(!m.canMerge)
                    HStack{
                        sectionTitle("分组")
                        Spacer()
                        Button{m.addingGroup=true}label:{Image(systemName:"plus")}.buttonStyle(CoveIcon()).padding(.top,7).help("新建分组").accessibilityLabel("新建分组")
                    }
                    ForEach(m.groups){g in nav(g.id,g.name,"folder",counts.folders[g.id,default:0])}
                    if !counts.tags.isEmpty {
                        sectionTitle("标签")
                        ForEach(counts.tags,id:\.self){t in nav("#"+t,t,"number")}
                    }
                    Divider().padding(.vertical,8)
                    nav("bin","回收站","trash",counts.trash)
                }.padding(.bottom,8)
            }
            Divider()
            footer
        }.padding(.horizontal,10).background(blue.opacity(0.045))
    }
    private var footer:some View{
        VStack(alignment:.leading,spacing:3){
            HStack(spacing:5){
                if m.savingChanges {ProgressView().controlSize(.small);Text("保存中 · "+String(m.pendingWrites)+" 项")}
                else {
                    Image(systemName:m.hasCloudConflict ? "exclamationmark.icloud":m.cloud=="本机文件" ? "internaldrive":"icloud")
                        .foregroundStyle(m.hasCloudConflict ? Color.orange:blue)
                    Button(m.cloud){m.showWorkspace=true}.buttonStyle(.plain).lineLimit(2).help("查看本机保存时间和恢复记录").disabled(!m.canMerge)
                }
                Spacer(minLength:2)
                Menu{
                    Button("合并 iCloud 冲突版本"){m.previewMerge()}
                    Button("合并 KDBX 副本…"){m.pickMerge()}
                }label:{Image(systemName:"arrow.triangle.merge")}.menuStyle(.borderlessButton).fixedSize().disabled(!m.canMerge).help("合并密码库")
                Button{m.refreshCloud(manual:true)}label:{Image(systemName:"arrow.clockwise")}.buttonStyle(CoveIcon()).disabled(m.savingChanges).help("检查 iCloud 并读取最新版本").accessibilityLabel("检查同步")
            }.font(.callout).padding(.leading,5)
            HStack(spacing:6){
                Button("同步与恢复"){m.managingBackups=true}.disabled(!m.canMerge)
                Spacer(minLength:0)
                Button("授权中心"){m.managingApprovals=true}.disabled(!m.canMerge || m.managingBackups)
            }.buttonStyle(.link).padding(.horizontal,6).frame(height:26)
            HStack(spacing:6){
                if m.offersPIN{
                    PINSettingsButton(m:m).buttonStyle(.plain)
                }else{
                    Button{touchOptions=true}label:{
                        HStack(spacing:4){Image(systemName:"touchid");Text(m.touchEnabled ? "Touch ID 已开":"开启 Touch ID")}.fixedSize()
                    }.buttonStyle(.plain).disabled(m.savingChanges || m.stale || m.edgeActive)
                    .confirmationDialog("本机指纹解锁",isPresented:$touchOptions,titleVisibility:.visible){
                        Button(m.touchEnabled ? "重新验证并设置":"开启并验证 Touch ID"){m.authenticateVault(enroll:true)}
                        if m.touchEnabled {Button("关闭并移除本机凭据",role:.destructive){m.disableTouch()}}
                        Button("取消",role:.cancel){}
                    }message:{Text("仅在这台 Mac 上保存当前库的加密主密码。这台 Mac 当前用户已录入的指纹均可解锁。请保留主密码。")}
                }
                Spacer(minLength:0)
                Circle().fill(m.bridgeOnline ? Color.green:Color.secondary).frame(width:6,height:6)
                Text(m.bridgeOnline ? "Edge 就绪":"Edge 离线")
            }.font(.system(size:11)).foregroundStyle(.secondary).padding(.horizontal,4).frame(height:25)
            Divider().padding(.vertical,5)
            HStack(spacing:3){
                VStack(alignment:.leading,spacing:3){
                    Text(m.file?.lastPathComponent ?? "").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text("KDBX "+m.format).foregroundStyle(.secondary).font(.caption)
                }
                Spacer(minLength:2)
                SettingsLink{Image(systemName:"gearshape")}.buttonStyle(CoveIcon()).help("设置  ⌘,").accessibilityLabel("设置")
                Button{m.lock()}label:{Image(systemName:"lock")}.buttonStyle(CoveIcon()).help("锁定或换库  ⌘L").accessibilityLabel("锁定密码库")
            }.padding(.leading,5).padding(.bottom,8)
        }.padding(.top,6).padding(.horizontal,4)
    }
}

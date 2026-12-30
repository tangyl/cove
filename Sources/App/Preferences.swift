import SwiftUI

struct CovePreferences:View {
    @ObservedObject var m:Library
    @AppStorage("idleMinutes") private var idle=5
    @AppStorage("clipboardSeconds") private var clipboard=20
    @AppStorage("promptOnLaunch") private var prompt=true
    @AppStorage("rememberRecent") private var recent=false
    @AppStorage("compactList") private var compact=false
    @AppStorage("flatPackageList") private var flat=false
    @AppStorage("approveNewImports") private var approveImports=false
    @State private var confirmRemoval=false
    @Environment(\.openWindow) private var openWindow
    private var active:Bool{m.canMerge && !m.managingApprovals && !m.managingBackups}
    private func panel(_ backups:Bool){
        guard active else{return}
        m.settingsWindow?.close()
        openWindow(id:"main")
        if backups{m.managingBackups=true}
        else{m.managingApprovals=true}
    }
    var body:some View{
        TabView{
            Form{
                Section("浏览"){
                    HStack{
                        Toggle("在本机加密记录最近使用",isOn:$recent)
                            .onChange(of:recent){_,value in if !value{m.eraseRecent()}}
                        Spacer()
                        Button("清空"){m.eraseRecent()}.disabled(!m.opened || m.activity.recent.isEmpty)
                    }.disabled(!m.opened)
                    Picker("条目列表",selection:$compact){
                        Text("标准").tag(false)
                        Text("紧凑").tag(true)
                    }.pickerStyle(.segmented)
                    Picker("服务器分组",selection:$m.byMachine){
                        Text("按机器").tag(true)
                        Text("按环境").tag(false)
                    }.disabled(m.busy || m.savingChanges || m.selecting)
                    Picker("文件包显示",selection:$flat){
                        Text("按目录浏览").tag(false)
                        Text("列出全部路径").tag(true)
                    }
                }
                Section("本机"){
                    LabeledContent("Cove",value:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("密码库",value:m.opened ? (m.file?.lastPathComponent ?? "已解锁"):"已锁定")
                    LabeledContent("快速搜索",value:m.hotkeyOK ? "全局 ⇧⌘空格 · 应用内 ⌘K":"应用内 ⌘K · 全局快捷键不可用")
                    LabeledContent("Edge 助手",value:m.bridgeOnline ? "已就绪":"未启动")
                }
            }.tabItem{Label("通用",systemImage:"gearshape")}
            Form{
                Section("自动保护"){
                    Picker("无操作后锁定",selection:$idle){ForEach(CoveDefaults.lockOptions,id:\.self){Text("\($0) 分钟").tag($0)}}
                    Picker("复制后清除剪贴板",selection:$clipboard){ForEach(CoveDefaults.clipOptions,id:\.self){Text("\($0) 秒").tag($0)}}
                    Text("锁屏、睡眠或切换用户时始终锁库。仅清除 Cove 最近复制且未被替换的内容。").font(.callout).foregroundStyle(.secondary)
                }
                if m.supportsPIN {
                    Section(m.requiresLid ? "合盖 PIN":"本机 PIN"){
                        if m.opened {
                            HStack{
                                Text(m.pinSession == nil ? "当前库未启用":m.usingPIN ? "当前可用":"已设置 · 合盖外接屏幕时可用")
                                Spacer()
                                PINSettingsButton(m:m)
                            }
                            Text(m.requiresLid ? "每次启动先解锁一次。仅合盖使用外接屏幕时可用 PIN，开盖恢复指纹验证。":"每次启动先用主密码。随后可用 PIN 解锁和审批，连续输错 5 次后暂停。设置仅保存在本机。")
                                .font(.callout).foregroundStyle(.secondary)
                        }else{Text("使用主密码解锁后可管理 PIN。").foregroundStyle(.secondary)}
                    }
                }
                if m.requiresLid {
                    Section("Touch ID"){
                        Toggle("打开主窗口时自动提示指纹解锁",isOn:$prompt)
                        if m.opened {
                            HStack{
                                Text(m.touchEnabled ? "当前库已开启":"当前库未开启")
                                Spacer()
                                Button(m.touchEnabled ? "重新验证":"开启并验证"){m.authenticateVault(enroll:true)}
                                if m.touchEnabled{Button("关闭…"){confirmRemoval=true}}
                            }.disabled(!active || m.stale)
                            Text("仅在此 Mac 保存加密的解锁凭据。请保留主密码。").font(.callout).foregroundStyle(.secondary)
                        }else{Text("解锁后可管理当前库的 Touch ID。").foregroundStyle(.secondary)}
                    }
                }
            }.tabItem{Label("安全",systemImage:"lock.shield")}
            Form{
                Section("当前密码库"){
                    if m.opened,let file=m.file{
                        let archive=VaultBackups(root:m.backupDirectory,file:file)
                        LabeledContent("密码库格式",value:"KDBX "+m.format)
                        LabeledContent("同步状态",value:m.cloud)
                        if m.replica != nil{
                            LabeledContent("打开方式",value:"本机优先 · 后台同步")
                        }
                        if !m.unlockReport.isEmpty {
                            Text(m.unlockReport).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        LabeledContent("已用容量",value:VaultBackups.size(m.bytes?.count ?? 0)+" / 64 MiB")
                        LabeledContent("自动整理备份",value:archive.automatic ? "已开启":"已关闭")
                        HStack{
                            Button("检查同步"){m.refreshCloud(manual:true)}.disabled(!active)
                            Spacer()
                            Button("格式升级与备份…"){panel(true)}.disabled(!active)
                        }
                    }else{Text("请先解锁密码库。")}
                }
                Section("本机备份"){
                    Text("在「同步与恢复」中可升级 KDBX 格式、演练恢复和管理备份。升级与回滚前的原件不参与自动整理。").foregroundStyle(.secondary)
                    Button("打开备份目录"){NSWorkspace.shared.open(m.backupDirectory)}
                        .disabled(!FileManager.default.fileExists(atPath:m.backupDirectory.path))
                }
            }.tabItem{Label("同步与备份",systemImage:"icloud")}
            Form{
                Section("文件与命令行"){
                    Toggle("命令行向普通包新增文件也需要 "+m.authName,isOn:$approveImports)
                    Text("覆盖、导出和访问受保护包的内容仍需逐次验证。预览不会写入文件。").font(.callout).foregroundStyle(.secondary)
                    LabeledContent("单个文件 / 每批导入",value:"8 MiB / 16 MiB")
                }
                Section("命令授权"){
                    HStack{
                        Text("管理本机权限、限时授权和操作审计。")
                        Spacer()
                        Button("授权中心…"){panel(false)}.disabled(!active)
                    }
                    ToolInstructions()
                    Text("cove --help   ·   cove --guide   ·   cove auth list").font(.callout.monospaced()).textSelection(.enabled)
                }
            }.tabItem{Label("文件与 CLI",systemImage:"terminal")}
        }.formStyle(.grouped).frame(width:540,height:466)
        .background(SettingsWindowReader(m:m))
        .confirmationDialog("关闭此库的 Touch ID 并移除本机解锁凭据？",isPresented:$confirmRemoval,titleVisibility:.visible){
            Button("关闭并移除",role:.destructive){if active{m.disableTouch()}}
            Button("取消",role:.cancel){}
        }
    }
}

private struct SettingsWindowReader:NSViewRepresentable{
    let m:Library
    func makeNSView(context:Context)->NSView{WindowProbe(m)}
    func updateNSView(_ v:NSView,context:Context){}
    final class WindowProbe:NSView{
        weak var library:Library?
        init(_ m:Library){library=m;super.init(frame:.zero)}
        required init?(coder:NSCoder){nil}
        override func viewDidMoveToWindow(){super.viewDidMoveToWindow();if let window{library?.settingsWindow=window}}
    }
}

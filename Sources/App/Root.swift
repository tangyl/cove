import SwiftUI

struct Root:View {
    @ObservedObject var m:Library
    private var emptyDetail:some View{
        let folded=m.grouped && !m.buckets.isEmpty
        let searching = !m.query.isEmpty
        let title=folded ? "分组已收起":searching ? "没有匹配的条目":m.scope=="bin" ? "回收站为空":"这里还没有条目"
        return VStack(spacing:14){
            Image(systemName:folded ? "rectangle.expand.vertical":searching ? "magnifyingglass":m.scope=="bin" ? "trash":"square.stack.3d.up")
                .font(.system(size:30)).foregroundStyle(blue).frame(width:68,height:68)
                .background(blue.opacity(0.09),in:RoundedRectangle(cornerRadius:19))
            Text(title).font(.title2.bold())
            if folded{Button("展开所有分组"){m.collapsed=[];m.clearMarks()}}
            else if searching{
                Text("试试更短的关键词，或按 ⌘F 搜索全部条目。").foregroundStyle(.secondary)
                HStack{
                    Button("清除搜索"){m.query=""}
                    if m.scope != "all" && m.locatedOrigin==nil{
                        Button("在全部条目中查找"){m.filterAllKeepingQuery()}
                    }
                }
            }else if m.scope=="bin"{Text("移入回收站的条目可以在这里恢复。").foregroundStyle(.secondary)}
            else if m.scope=="due"{Text("当前没有需要处理的凭据提醒。").foregroundStyle(.secondary)}
            else if m.scope=="star"{Text("点按条目详情中的星标，即可在这里快速找到它。").foregroundStyle(.secondary)}
            else if m.scope=="kube"{
                Text("选择 kubeconfig，按上下文管理集群身份。").foregroundStyle(.secondary)
                Button("导入 kubeconfig…"){m.newRow()}.buttonStyle(.borderedProminent).disabled(!m.canImportKube)
            }
            else{Button("新建条目"){m.newRow()}.buttonStyle(.borderedProminent)}
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    var body:some View {
        ZStack {
            if m.opened {
                VStack(spacing:0){
                    if let panel=m.reviewPanel{
                        HStack(spacing:10){
                            Image(systemName:m.approvalIcon).foregroundStyle(blue)
                            Text("有一项请求正在等待授权")
                            Spacer()
                            Button("查看待授权请求"){panel.reveal()}
                        }.padding(.horizontal,16).padding(.vertical,8).background(blue.opacity(0.08))
                    }
                    if !m.approvalError.isEmpty{
                        HStack{
                            Label("本机授权或审计不可用，自动批准已暂停。",systemImage:"exclamationmark.triangle")
                            Button("授权中心"){m.managingApprovals=true}.disabled(!m.canMerge)
                        }.padding(7).foregroundStyle(.orange)
                    }
                    StorageNotice(m:m)
                    if !m.pendingItems.isEmpty || !m.localWarning.isEmpty{
                        HStack{
                            Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(m.localWarning.isEmpty ? "发现 "+String(m.pendingItems.count)+" 份待处理的本机记录":m.localWarning)
                            Button("查看恢复记录"){m.showWorkspace=true}.disabled(!m.canMerge)
                        }.padding(7)
                    }
                    if let pattern=m.domainSuggestion{DomainSuggestion(m:m,pattern:pattern)}
                    if !m.failedEdits.isEmpty && m.draft==nil {
                        HStack{Text("有未保存的输入，锁定前请逐条取回。")
                            Button("取回编辑"){var row=m.failedEdits.removeFirst();if !m.rows.contains(where:{$0.id==row.id}){row.id=""};if !m.groups.contains(where:{$0.id==row.group}){row.group=m.groups.first?.id ?? ""};m.draft=row}
                        }.padding(8)
                    }
                    if m.replicaConflict || (m.replica != nil && m.reloadFailed){
                        HStack{
                            Label(m.replicaConflict ? "本机修改已保留，请核对有冲突的条目。":"云端版本无法验证，已暂停同步和对外授权。",systemImage:"exclamationmark.icloud")
                            Spacer()
                            Button(m.replicaConflict ? "处理冲突":"重新核对"){m.refreshCloud(manual:true)}.disabled(!m.canMerge)
                            Button("锁定"){m.lock()}
                        }.padding(10).background(.orange.opacity(0.14))
                    }else if m.stale {HStack{Text(m.hasCloudConflict ? "iCloud 冲突未解决，保存已暂停。":"数据库有变化，已暂停保存。结束编辑后刷新，或重新解锁。");if m.hasCloudConflict{Button("处理冲突"){m.previewMerge()}.disabled(!m.canMerge)};Button("锁定"){m.lock()}}.padding(10).frame(maxWidth:.infinity).background(.orange.opacity(0.14))}
                    if !m.problem.isEmpty && m.draft==nil && !m.addingGroup {HStack{Text(m.problem);Button("知道了"){m.problem=""}}.padding(10).foregroundStyle(.orange)}
                    GeometryReader{bounds in
                        let listWidth=min(352,max(285,bounds.size.width-676))
                        HStack(spacing:0){
                            Sidebar(m:m).frame(width:214)
                            Divider()
                            Browser(m:m).frame(width:listWidth)
                            Divider()
                            if let r=m.selected {Detail(m:m,r:r).id(r.id).frame(minWidth:460,maxWidth:.infinity)}
                            else if m.scope=="files" && m.query.isEmpty {
                                VStack(spacing:14){
                                    Image(systemName:"doc.badge.plus").font(.system(size:38)).foregroundStyle(blue)
                                    Text("新建恢复文件包").font(.title2.bold())
                                    Text("文件作为加密附件保存在当前 KDBX 中，随密码库同步。").foregroundStyle(.secondary)
                                    Button("选择文件或文件夹…"){m.importFiles()}.buttonStyle(.borderedProminent)
                                    Text("请在库外另存一份解锁本库所需的恢复材料。").font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
                                .dropDestination(for:URL.self){urls,_ in m.dropFiles(urls,into:nil)}
                            }
                            else if m.lookingUp{ProgressView("正在搜索…").frame(maxWidth:.infinity,maxHeight:.infinity)}
                            else {emptyDetail}
                        }
                    }.background(card)
                }.disabled(m.busy || m.quitWaiting)
            } else {Gate(m:m).id(m.epoch)}
            if let recovery=m.recoveryURL,m.opened {
                VStack{HStack{Text("有未写入主库的加密副本")
                    Button("合并恢复副本"){m.previewMerge(recovery)}.disabled(!m.canMerge)
                    Button("在 Finder 查看"){NSWorkspace.shared.activateFileViewerSelecting([recovery])}
                    Button("关闭"){m.recoveryURL=nil}
                }.padding(10).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12));Spacer()}.padding(10)
            }
            if (m.busy || m.quitWaiting) && m.draft==nil && !m.addingGroup {
                HStack{ProgressView().controlSize(.small);Text(m.quitWaiting ? "保存完成后退出…":m.progress)}.padding(18).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)).shadow(radius:10)
            }
            if m.opened && !m.quitWaiting && !m.undoTargets.isEmpty && m.toast.isEmpty {
                VStack{Spacer();HStack(spacing:16){
                    Text("已移入回收站 · "+String(m.undoTargets.count)+" 项").foregroundStyle(.white)
                    Button("撤销"){m.undoTrash()}.buttonStyle(.borderedProminent).tint(blue)
                }.padding(.horizontal,16).padding(.vertical,9).background(Color.black.opacity(0.88),in:Capsule()).padding(.bottom,36)}
            }
            if !m.toast.isEmpty {VStack{Spacer();Text(m.toast).padding(.horizontal,18).padding(.vertical,11).foregroundStyle(.white).background(Color.black.opacity(0.85),in:Capsule()).padding(.bottom,30)}.allowsHitTesting(false)}
        }
        .sheet(isPresented:$m.duplicatesOpen){DuplicatesPanel(m:m)}
        .sheet(isPresented:$m.showWorkspace){RecoveryPanel(m:m)}
        .sheet(isPresented:$m.managingBackups){if let file=m.file{BackupPanel(m:m,archive:VaultBackups(root:m.backupDirectory,file:file))}}
        .sheet(isPresented:$m.managingApprovals,onDismiss:{
            defer{m.centerEditID=nil}
            if let id=m.centerEditID,m.opened,!m.stale,!m.busy,!m.savingChanges,m.draft==nil,let row=m.rows.first(where:{$0.id==id && !$0.bin && !$0.isFile && !$0.isNote}){m.draft=row}
        }){ApprovalPanel(m:m)}
        .sheet(item:$m.mergeInput){input in MergeSheet(m:m,input:input)}
        .sheet(item:$m.draft){r in if r.isKube{KubeEditor(m:m,row:r)}else{Editor(m:m,row:r)}}
        .sheet(isPresented:$m.addingGroup){GroupForm(m:m)}
    }
}

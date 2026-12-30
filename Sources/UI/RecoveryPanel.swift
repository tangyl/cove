import SwiftUI

struct RecoveryPanel:View{
    @ObservedObject var m:Library
    @State private var discard:PendingItem?
    @State private var reset=false
    @State private var master=""
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            HStack{
                Label("保存与本机恢复",systemImage:"clock.arrow.circlepath").font(.title2.bold())
                Spacer()
                Button("完成"){m.showWorkspace=false}.keyboardShortcut(.cancelAction)
            }
            VStack(spacing:10){
                HStack{Text("等待写入").foregroundStyle(.secondary);Spacer();Text("\(m.pendingWrites) 项")}
                HStack{Text("最近一次本机保存").foregroundStyle(.secondary);Spacer();Text(m.activity.saved?.formatted() ?? "暂无记录")}
                HStack{Text("同步").foregroundStyle(.secondary);Spacer();Text(m.cloud)}
            }.padding(14).background(subtle,in:RoundedRectangle(cornerRadius:12))
            if let replica=m.replica{
                VStack(alignment:.leading,spacing:8){
                    Label(m.replicaPending ? "修改已加密保存在这台 Mac，等待同步":m.replicaVerified ? "本机副本已核对":"正在使用本机加密副本",
                          systemImage:m.replicaVerified ? "checkmark.icloud":"internaldrive")
                    Text("解锁后自动核对 iCloud。核对前可在本机查看和编辑，浏览器填充、命令授权和服务器连接暂时停用。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    HStack{
                        Button("检查同步"){m.showWorkspace=false;m.refreshCloud(manual:true)}
                        if m.replicaPending{
                            Button("在访达显示待同步副本"){NSWorkspace.shared.activateFileViewerSelecting([replica.pending])}
                                .help("这是加密的 KDBX。需要独立备份时请复制，不要移动或改写。")
                        }
                    }.buttonStyle(.link)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }else{Text("恢复记录仅保存在这台 Mac。").foregroundStyle(.secondary)}
            if !m.localWarning.isEmpty{
                Text(m.localWarning).foregroundStyle(.orange)
                if m.local==nil{
                    if m.recoveryWithMaster{
                        SecureField("重建本机恢复库前，请核对当前主密码",text:$master)
                            .textFieldStyle(.roundedBorder)
                            .onDisappear{master=""}
                            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in master=""}
                    }
                    Button("封存旧目录并新建本机恢复库…"){reset=true}.disabled(m.busy || m.stale || (m.recoveryWithMaster && master.isEmpty))
                        .confirmationDialog("保留旧目录并重新开始？",isPresented:$reset,titleVisibility:.visible){
                            Button("验证后封存"){
                                let value=master;master=""
                                Task{await m.rebuildLocal(master:value)}
                            }
                        }message:{Text("旧草稿和恢复记录将保留在单独的本机目录，无法在新列表中打开。若需要找回旧草稿，请先保留旧主密码和目录。主库不变。")}
                }
            }
            Divider()
            HStack{
                Text("待处理记录").font(.headline)
                Spacer()
                Button(m.legacyRecoveryCount==0 ? "选择历史恢复副本…":"查看旧版副本（\(m.legacyRecoveryCount)）…"){
                    m.showWorkspace=false
                    DispatchQueue.main.async{m.pickMerge(in:m.backupDirectory.appendingPathComponent("Recovery"))}
                }.disabled(!m.canMerge)
            }
            if m.pendingItems.isEmpty{
                ContentUnavailableView("没有待处理的记录",systemImage:"checkmark.circle")
            }else{
                ScrollView{
                    ForEach(m.pendingItems){item in
                        HStack{
                            Image(systemName:item.kind=="draft" ? "square.and.pencil":"doc.badge.clock").foregroundStyle(blue)
                            VStack(alignment:.leading){
                                Text(item.kind=="draft" ? "未完成的编辑":"未确认的后台操作")
                                Text(item.date.formatted()).foregroundStyle(.secondary).font(.callout)
                            }
                            Spacer()
                            Button(item.kind=="draft" ? "继续编辑":"预览合并"){
                                m.showWorkspace=false
                                Task{await Task.yield();await m.resume(item)}
                            }.disabled(!m.canMerge || m.stale)
                            Button("放弃…"){discard=item}.disabled(!m.canMerge)
                        }.padding(.vertical,6)
                        Divider()
                    }
                }
            }
            Text("预览会从原始快照生成独立 KDBX，核对后再写入。主库有冲突时请先处理同步。").font(.callout).foregroundStyle(.secondary)
        }.padding(22).frame(width:540,height:445)
        .confirmationDialog("放弃这份恢复记录？此操作不可撤销。",isPresented:Binding(get:{discard != nil},set:{if !$0{discard=nil}}),titleVisibility:.visible,presenting:discard){item in
            Button("放弃记录",role:.destructive){m.removePending(item)}
        }
    }
}

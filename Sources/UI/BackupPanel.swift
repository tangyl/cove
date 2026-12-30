import SwiftUI
import UniformTypeIdentifiers

struct StorageNotice:View {
    @ObservedObject var m:Library
    var body:some View{
        let count=m.summary.isolated
        let used=m.bytes?.count ?? 0
        let warning=VaultBackups.warning(used)
        if count>0 || warning != nil {
            HStack{
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                if count>0 {Text("已隔离 \(count) 个异常文件包")}
                if let warning {Text(warning+" · "+VaultBackups.size(used))}
                Spacer()
                Button("同步与恢复"){m.managingBackups=true}.disabled(!m.canMerge)
            }.font(.callout).padding(10).background(.orange.opacity(0.12))
        }
    }
}

struct BackupPanel:View {
    @ObservedObject var m:Library
    let archive:VaultBackups
    @State private var items=[BackupItem]()
    @State private var candidates=[BackupItem]()
    @State private var automatic=false
    @State private var working=false
    @State private var status=""
    @State private var inspection:Response?
    @State private var source:Data?
    @State private var base:Data?
    @State private var chosen:BackupDifference?
    @State private var cleaning=false
    @State private var enabling=false
    @State private var search=""
    @State private var sourceLabel=""
    @State private var showPolicy=false
    @State private var showFormat=false
    var ready:Bool {m.packageReady && !working && m.file==archive.file}
    var body:some View{
        VStack(alignment:.leading,spacing:15){
            HStack{
                Text("同步与恢复").font(.title2.bold())
                Spacer()
                if working{ProgressView().controlSize(.small)}
                Button("完成"){m.managingBackups=false}.keyboardShortcut(.cancelAction).disabled(working)
            }
            overview
            if !status.isEmpty{Text(status).font(.callout).foregroundStyle(.secondary)}
            if showFormat {
                FormatPanel(m:m,archive:archive,items:items,working:$working,back:{showFormat=false},reload:load)
            }
            else if let inspection {report(inspection)}
            else if showPolicy {policy}
            else {history}
        }.padding(24).frame(width:730,height:550)
        .interactiveDismissDisabled(working)
        .task{automatic=archive.automatic;await load()}
        .alert("恢复这条记录？",isPresented:Binding(get:{chosen != nil},set:{if !$0{chosen=nil}}),presenting:chosen){entry in
            Button("取消",role:.cancel){}
            Button("验证并恢复"){Task{await recover(entry)}}
        }message:{entry in
            Text("「\(entry.title)」将使用备份中的内容，包括附件、网站匹配与授权设置。当前主库会先备份。恢复后随主库同步。")
        }
        .alert("将 \(candidates.count) 份自动备份移到废纸篓？",isPresented:$cleaning){
            Button("取消",role:.cancel){}
            Button(enabling ? "清理并启用自动整理":"仅清理这一次",role:.destructive){Task{await clean()}}
        }message:{Text(enabling ? "今后本库正常保存后也会按此规则整理。手动备份、合并原件和恢复副本会保留。":"仅处理刚才列出的备份。")}
    }
    var overview:some View{
        let n=m.bytes?.count ?? 0
        return HStack(spacing:20){
            VStack(alignment:.leading,spacing:8){
                Label(m.cloud,systemImage:"icloud").lineLimit(1)
                Text(archive.file.lastPathComponent).font(.caption).foregroundStyle(.secondary)
            }.frame(width:175,alignment:.leading)
            VStack(alignment:.leading,spacing:7){
                Text("主库  "+VaultBackups.size(n)+" / 64 MiB").monospacedDigit()
                ProgressView(value:Double(n),total:Double(VaultBackups.limit)).tint(VaultBackups.warning(n)==nil ? blue:.orange)
            }
            VStack(alignment:.leading,spacing:6){
                Text("本机备份  \(items.count) 份")
                Text(VaultBackups.size(items.reduce(0){$0+$1.size})).font(.caption).foregroundStyle(.secondary)
            }
            Button("立即备份"){Task{await snapshot()}}.buttonStyle(.borderedProminent).disabled(!ready)
        }.padding(15).background(subtle,in:RoundedRectangle(cornerRadius:12))
    }
    var history:some View{
        VStack(alignment:.leading,spacing:10){
            HStack(spacing:12){
                Image(systemName:"lock.doc").foregroundStyle(blue)
                Text("KDBX "+m.format).font(.headline)
                if ["3.1","4.0"].contains(m.format){
                    Text("可升级到 4.1").foregroundStyle(.secondary)
                }
                Spacer()
                Button(m.format=="4.1" ? "格式与回滚…":"升级格式…"){status="";showFormat=true}.disabled(working)
            }.padding(.horizontal,3)
            Divider()
            HStack{
                Text("当前库的备份").font(.headline)
                Spacer()
                Button("选择其他副本…"){pick()}.disabled(working)
                Button(automatic ? "自动整理已开启":"保留策略"){showPolicy=true}.disabled(working)
            }
            if items.isEmpty{Text("此路径暂无本机备份。可立即备份或选择其他 KDBX 副本。").foregroundStyle(.secondary)}
            List(items){item in
                HStack{
                    summary(item)
                    Button("在 Finder 中显示"){NSWorkspace.shared.activateFileViewerSelecting([item.url])}.buttonStyle(.link)
                    Button("恢复演练"){Task{await inspect(item.url)}}.disabled(working)
                }.padding(.vertical,3)
            }.listStyle(.inset)
            HStack{
                Text("演练只读取副本，核对可解锁性并列出可恢复的差异。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("打开备份目录"){NSWorkspace.shared.open(archive.root)}
            }
        }
    }
    func summary(_ item:BackupItem)->some View{
        HStack{
            Text(item.formatLabel ?? (item.manual ? "手动":"自动")).foregroundStyle(item.manual ? blue:Color.secondary)
            Text(item.date.formatted(date:.numeric,time:.standard)).monospacedDigit()
            Spacer()
            Text(VaultBackups.size(item.size)).foregroundStyle(.secondary)
        }
    }
    var policy:some View{
        VStack(alignment:.leading,spacing:10){
            HStack{
                Button("返回"){showPolicy=false}
                Text("保留策略").font(.headline)
                Spacer()
                if automatic {Button("关闭自动整理"){UserDefaults.standard.set(false,forKey:archive.preference);automatic=false}}
            }
            Text("最近 24 小时全部保留，之后至 30 天每天一份，再至 12 个月每月一份。始终保留最新一份。只整理当前库路径下 Cove 生成的自动备份。")
            Text("待移到废纸篓  \(candidates.count) 份 · "+VaultBackups.size(candidates.reduce(0){$0+$1.size})).foregroundStyle(.secondary)
            List(candidates){item in summary(item).help(item.url.lastPathComponent)}.listStyle(.inset)
            HStack{
                Text("格式变更原件、手动备份和恢复副本不参与整理。").font(.caption)
                Spacer()
                Button("清理一次…"){enabling=false;cleaning=true}.disabled(candidates.isEmpty || !ready)
                if !automatic{Button("启用自动整理…"){enabling=true;cleaning=true}.disabled(!ready)}
            }
        }.disabled(working)
    }
    func report(_ result:Response)->some View{
        let entries=(result.differences ?? []).filter{search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)}
        return VStack(alignment:.leading,spacing:10){
            HStack{
                Button("返回"){clear()}.disabled(working)
                Text(sourceLabel).lineLimit(1).truncationMode(.middle)
                Spacer()
                TextField("按备份标题搜索",text:$search).frame(width:160)
            }
            Text("已解锁备份 · \(result.checked ?? 0) 条记录 · \(result.damaged ?? 0) 个异常文件包").font(.headline)
            if base != m.bytes{Text("主库已更新，请返回重新演练。").foregroundStyle(.orange)}
            if entries.isEmpty{Text("没有符合条件的差异。")}
            List(entries){entry in
                HStack{
                    Text(entry.title).lineLimit(1)
                    Spacer()
                    Text(entry.kind+" · "+entry.state).foregroundStyle(.secondary)
                    Button("恢复此条…"){chosen=entry}.disabled(!ready || entry.state=="备份异常" || base != m.bytes)
                }
            }.listStyle(.inset)
            Text("仅列出备份中可用条目的内容差异和异常。恢复单条会保留当前分组，缺失或已删除的条目恢复到根分组。").font(.caption).foregroundStyle(.secondary)
        }
    }
    func clear(){inspection=nil;source=nil;base=nil;search="";status=""}
    func pick(){
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[UTType(filenameExtension:"kdbx") ?? .data]
        if panel.runModal() == .OK,let url=panel.url{Task{await inspect(url)}}
    }
    func load()async{
        let store=archive
        do{
            let result=try await Task.detached{try store.list()}.value
            items=result;candidates=archive.candidates(result)
            if UserDefaults.standard.bool(forKey:archive.preference+".failed"){status="上次自动整理未完成，请检查备份目录。"}
        }catch{status="无法读取备份目录。"}
    }
    func snapshot()async{
        guard ready,let bytes=m.bytes else{return}
        working=true;defer{working=false}
        let store=archive
        do{
            let copy=m.replica
            try await Task.detached{try store.snapshot(bytes,replica:copy)}.value
            status="已保存并复核手动加密备份。";await load()
        }catch{status=(error as? Failure ?? .disk).rawValue}
    }
    func clean()async{
        guard ready else{return}
        let store=archive,preview=candidates,token=m.session,enable=enabling
        working=true;defer{working=false}
        do{
            guard await m.approveAction("Cove · 整理本机自动备份"),token==m.session,m.managingBackups else{status="已取消整理。";return}
            try await Task.detached{try store.rotate(preview)}.value
            if enable{UserDefaults.standard.set(true,forKey:store.preference);automatic=true}
            UserDefaults.standard.removeObject(forKey:store.preference+".failed")
            status="已整理 \(preview.count) 份自动备份。"
        }catch{status="整理未完成，请重新核对备份列表。"}
        await load()
    }
    func inspect(_ url:URL)async{
        guard !working,let bytes=m.bytes,let worker=m.workerURL else{return}
        let token=m.session,pw=m.password
        working=true;status="正在解锁并核对备份…";defer{working=false}
        do{
            let (other,result)=try await Task.detached{
                let copy=try Store.read(url)
                return (copy,try Store.run(Request(op:"inspectBackup",password:pw,blob:bytes,other:copy),worker:worker))
            }.value
            guard token==m.session,m.managingBackups else{return}
            source=other;base=bytes;inspection=result;sourceLabel=url.lastPathComponent;status=""
        }catch{status=(error as? Failure ?? .disk).rawValue}
    }
    func recover(_ entry:BackupDifference)async{
        guard ready,let bytes=base,let other=source,bytes==m.bytes,let worker=m.workerURL else{return}
        let token=m.session,store=archive
        working=true;defer{working=false}
        guard await m.approveAction("Cove · 恢复单条备份"),token==m.session,m.managingBackups,m.packageReady,m.bytes==bytes else{status="已取消或主库已变化。";return}
        m.busy=true;m.mergeWriting=true;m.progress="正在恢复并复核…";status=m.progress
        defer{
            if token==m.session{m.busy=false}
            m.mergeWriting=false
            if m.quitWaiting{m.quitWaiting=false;NSApp.terminate(nil)}
        }
        do{
            let req=Request(op:"recoverEntry",password:m.password,blob:bytes,ids:[entry.id],other:other)
            let result=try await Task.detached{try Store.run(req,worker:worker)}.value
            guard token==m.session,m.managingBackups,let data=result.blob,m.bytes==bytes else{return}
            let copy=m.replica
            try await Task.detached{try Store.saveWorking(data,at:store.file,previous:bytes,backupDir:store.root,replica:copy)}.value
            guard token==m.session else{return}
            m.engine?.close();m.engine=nil;m.bytes=data;m.groups=result.groups;m.rows=Library.sortedRows(result.rows)
            if copy==nil{m.syncShortcuts(result.rows,file:store.file)}else{m.markReplicaSaved()};m.reconcileApprovals(result.rows)
            m.undoTargets=[:];m.originalFolders=[:];m.filter("all");m.chosen=entry.id
            m.lastStamp=nil;m.stale=copy==nil;m.managingBackups=false;m.busy=false
            m.message("单条已恢复，原库已备份");m.refreshCloud(manual:true)
        }catch{
            status=(error as? Failure ?? .disk).rawValue
            if token==m.session,error as? Failure == .conflict{m.stale=true}
        }
    }
}

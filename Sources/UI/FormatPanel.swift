import SwiftUI

private struct FormatLookup:Equatable {
    let bytes:Data?,items:[BackupItem]
}

private struct FormatPrompt:Identifiable {
    let id=UUID()
    let source:Data
    let point:BackupItem?
}

struct FormatPanel:View {
    @ObservedObject var m:Library
    let archive:VaultBackups,items:[BackupItem]
    @Binding var working:Bool
    let back:()->Void,reload:()async->Void
    @State private var point:BackupItem?
    @State private var prompt:FormatPrompt?
    @State private var master=""
    @State private var useMaster=false
    @State private var notice=""
    @State private var success=false
    @State private var looking=true

    private var upgrading:Bool{["3.1","4.0"].contains(m.format)}
    private var needsMaster:Bool{useMaster || (m.offersPIN && !m.usingPIN)}
    private var hasBackup:Bool{items.contains{$0.formatLabel=="升级前"}}
    private var canAct:Bool{upgrading || (m.format=="4.1" && point != nil)}
    private var action:String{upgrading ? "升级到 KDBX 4.1":"回滚到升级前"}
    var body:some View{
        VStack(alignment:.leading,spacing:13){
            HStack{
                Button(action:back){Label("备份列表",systemImage:"chevron.left")}.disabled(working)
                Spacer()
                Text("当前格式  KDBX "+m.format).foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:10){
                Label(upgrading ? "升级到 KDBX 4.1":"KDBX "+m.format,systemImage:"lock.doc").font(.title3.bold())
                if upgrading{
                    Text("使用 AES-256 和 Argon2id，主密码和文件位置保持不变。请先确认其他设备支持 KDBX 4.1，并暂停编辑。")
                    Text("Cove 会重新打开转换后的副本，核对分组、条目、历史和附件。校验通过并备份原件后，才会替换主库。")
                }else if let point{
                    Text("可回滚到 "+point.date.formatted(date:.numeric,time:.standard)+" 保留的升级前原件。回滚会恢复原来的格式和加密设置，当前 4.1 文件也会先备份。")
                }else if looking{Text("正在检查本机升级记录…")}
                else if hasBackup{
                    Text("当前密码库与本机升级时的版本不一致。为保留后续修改，已停用整库回滚。可返回备份列表，对「升级前」原件进行恢复演练。")
                }else{
                    Text("本机没有与当前密码库匹配的升级前原件。")
                }
                Text("主库变更会随原文件同步。升级和回滚前的加密原件仅保存在本机，不参与自动整理。").foregroundStyle(.secondary)
            }.fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                .padding(15).background(subtle,in:RoundedRectangle(cornerRadius:12))
            if !notice.isEmpty{
                Label(notice,systemImage:success ? "checkmark.circle.fill":"exclamationmark.triangle.fill")
                    .foregroundStyle(success ? Color.green:Color.orange).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            if working{HStack{ProgressView().controlSize(.small);Text(m.busy ? m.progress:"正在等待验证…")}}
            else if canAct{
                if let block=m.formatBlock{Text(block).foregroundStyle(.secondary)}
                HStack{
                    if needsMaster{
                        SecureField("当前主密码",text:$master).frame(width:190)
                        if useMaster && (!m.offersPIN || m.usingPIN){Button("改用 "+m.authName){useMaster=false;master=""}.buttonStyle(.link)}
                    }else{
                        Label(m.authName+" 验证",systemImage:m.approvalIcon).foregroundStyle(.secondary)
                        Button("使用主密码"){useMaster=true}.buttonStyle(.link)
                    }
                    Spacer()
                    Button(action+"…"){
                        if let bytes=m.bytes {prompt=FormatPrompt(source:bytes,point:upgrading ? nil:point)}
                    }.buttonStyle(.borderedProminent).disabled(looking || m.formatBlock != nil || (needsMaster && master.isEmpty))
                }
            }
        }
        .task(id:FormatLookup(bytes:m.bytes,items:items)){await findPoint()}
        .alert("确认"+action+"？",isPresented:Binding(get:{prompt != nil},set:{if !$0{prompt=nil}}),presenting:prompt){request in
            Button("取消",role:.cancel){master=""}
            Button("备份并"+(request.point==nil ? "升级":"回滚"),role:.destructive){Task{await start(request)}}
        }message:{_ in Text("将替换「"+archive.file.lastPathComponent+"」。请先停止在其他设备上编辑，等待同步完成。主库再次写入后将无法直接回滚。")}
    }
    private func findPoint()async{
        looking=true;point=nil
        if m.format=="4.1",let data=m.bytes{
            let store=archive,list=items
            let found=await Task.detached{store.rollbackPoint(in:list,for:data)}.value
            guard !Task.isCancelled,data==m.bytes else{return}
            point=found
        }
        looking=false
    }
    private func start(_ request:FormatPrompt)async{
        guard !working else{return}
        working=true;success=false;notice=""
        let password=needsMaster ? master:nil
        master=""
        defer{working=false}
        do{
            let report=try await m.changeFormat(archive,expected:request.source,rollback:request.point,master:password)
            notice="已"+(request.point==nil ? "升级":"回滚")+"并复核 "+String(m.rows.count)+" 条记录、"+String(report.revisions)+" 条历史、"+String(report.binaries)+" 个独立附件。"
            success=true
        }catch{
            if error as? Failure == .verify {
                notice="无法确认格式或内容完整一致，已停止替换。请保留原件并检查密码库。"
            }else{
                notice=(error as? MigrationIssue)?.rawValue ?? (error as? PINIssue)?.message ?? (error as? Failure ?? .disk).rawValue
            }
        }
        await reload()
    }
}

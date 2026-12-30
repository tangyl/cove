import SwiftUI

private final class KubeChoice:ObservableObject {
    @Published var selected=Set<String>()
    @Published var bind=false
}
private struct KubePreview:View {
    @ObservedObject var choice:KubeChoice
    let profiles:[KubeProfile],previous:[String:KubeProfile],issues:[String]
    let rule:ToolRule?
    var body:some View{
        VStack(alignment:.leading,spacing:10){
            HStack{
                Text("已选 \(choice.selected.count) / \(profiles.count) 个上下文").font(.headline)
                Spacer()
                Button("只选新增"){choice.selected=Set(profiles.filter{previous[$0.context]==nil}.map(\.context))}
                Button("清空"){choice.selected=[]}
            }.buttonStyle(.link)
            ScrollView{
                LazyVStack(alignment:.leading,spacing:8){
                    ForEach(profiles,id:\.context){k in
                        let old=previous[k.context]
                        let same=old.map(k.sameSource) ?? false
                        Toggle(isOn:Binding(get:{choice.selected.contains(k.context)},set:{include in
                            if include{choice.selected.insert(k.context)}else{choice.selected.remove(k.context)}
                        })){
                            VStack(alignment:.leading,spacing:4){
                                Text(k.context).fontWeight(.semibold)
                                Text(k.server).font(.callout.monospaced()).foregroundStyle(.secondary)
                                Text([k.identity,k.namespace,k.method,k.warning ?? ""].filter{!$0.isEmpty}.joined(separator:"  ·  ")).font(.callout)
                                if same{Text("已存在，跳过").foregroundStyle(.secondary)}
                                else if let old{Text("替换 "+old.identity+" @ "+old.server+"，停用原绑定").foregroundStyle(.orange)}
                                else if k.eks != nil{Text("导入后请关联 AWS 凭据").foregroundStyle(.secondary)}
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }.disabled(same).padding(10).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9))
                    }
                    ForEach(issues.indices,id:\.self){i in Label(issues[i],systemImage:"exclamationmark.circle").foregroundStyle(.orange)}
                }
            }
            if let rule{
                Toggle("为新增且有效的静态身份绑定 kubectl",isOn:$choice.bind)
                Text(rule.program+"  ·  SHA-256 "+rule.digest.prefix(16)+"…").font(.caption.monospaced()).textSelection(.enabled)
            }else{Text("未找到可绑定的 kubectl，可导入后在编辑页绑定。").foregroundStyle(.secondary)}
            Text("保留源文件。私钥或令牌将随当前 KDBX 加密同步。绑定后仍需审批命令。").font(.callout).foregroundStyle(.secondary)
        }.padding(4)
    }
}

extension Library {
    var canImportKube:Bool{canImportSSH}

    func enqueueKube(_ changes:[Mutation],complete:@escaping(Bool)->Void)throws{
        guard canImportKube,let file,let bytes,let worker=workerURL,try Store.working(file,replica)==bytes,!changes.isEmpty,
              changes.allSatisfy({$0.op=="edit" && $0.row?.kube != nil}) else{throw Failure.conflict}
        let run=SaveRun(self,file:file,worker:worker,previous:bytes),token=session
        try run.stage(changes)
        run.callbacks.append{[weak self] ok in
            guard let self,ok,self.session==token,self.opened,self.file==file else{complete(false);return}
            let verified=changes.allSatisfy{change in
                guard let row=change.row,let saved=self.rows.first(where:{$0.id==(change.newID ?? row.id)}) else{return false}
                return !saved.bin && saved.kube==row.kube && saved.tool==row.tool && saved.secret.isEmpty
            }
            if verified{
                self.filter("kube");self.chosen=changes.first?.newID ?? changes.first?.row?.id ?? ""
                self.message("已保存并核对 \(changes.count) 个 Kubernetes 上下文")
            }
            complete(verified)
        }
        startQueue(run)
    }

    func reviewKubeImport(source:URL?=nil,connection:FileHandle?=nil)async{
        let token=session,peer=connection.flatMap(Caller.init)
        problem=""
        func reply(_ value:String,ok:Bool=false){
            if let connection{try? PipeIO.send([ok ? "status":"error":value],connection)}
            if !ok,opened,session==token{problem=value}
        }
        guard canImportKube,let worker=workerURL,let file,let snapshot=bytes,let root=groups.first?.id,
              NSApp.modalWindow==nil,connection==nil || (peer != nil && !paused(.command)) else{return reply("请先解锁 Cove 并完成当前操作。")}
        let url:URL
        if let source{
            guard source.isFileURL,source.path.utf8.count<2048 else{return reply("请选择本机配置文件。")}
            url=source
        }
        else{
            let panel=NSOpenPanel();panel.title="选择 kubeconfig";panel.prompt="预览导入"
            panel.showsHiddenFiles=true;panel.allowsMultipleSelection=false
            let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kube")
            if FileManager.default.fileExists(atPath:folder.appendingPathComponent("config").path){panel.directoryURL=folder}
            guard panel.runModal() == .OK,let selected=panel.url,session==token else{return}
            url=selected
        }
        func valid()->Bool{
            session==token && self.file==file && bytes==snapshot && canImportKube &&
                (connection.map{Caller($0)==peer && LocalLink.waiting($0) && !paused(.command)} ?? true)
        }
        do{
            guard valid() else{throw Failure.conflict}
            if let connection{
                try PipeIO.send(["review":"导入前须在 Cove 核对上下文。","wait":"caller"],connection)
            }
            let sourceBytes=try KubeImport.readFile(url)
            let (initial,rule)=try await Task.detached{
                (try KubeImport.parse(sourceBytes,worker:worker),try? KubeProfile.binding())
            }.value
            guard valid() else{throw Failure.conflict}
            var plan=initial,contents=[String:Data](),refs=[String:URL]()
            if !plan.files.isEmpty,plan.files.count<=32{
                // Never follow paths supplied in the document, even relative ones.
                // An explicit file selection is required for each reference.
                let prompt=NSAlert();prompt.messageText="配置引用了 \(plan.files.count) 个外部文件"
                prompt.informativeText="Cove 不会自动读取引用路径。可以逐个手动选择，或只导入内嵌凭据。"
                prompt.addButton(withTitle:"只读取内嵌凭据");prompt.addButton(withTitle:"选择引用文件…")
                if prompt.runModal() == .alertSecondButtonReturn{
                    for path in plan.files{
                        guard valid() else{throw Failure.conflict}
                        let picker=NSOpenPanel();picker.message="为引用选择对应文件  "+Caller.safe(path)
                        picker.directoryURL=url.deletingLastPathComponent();picker.showsHiddenFiles=true
                        if picker.runModal() == .OK,let picked=picker.url{
                            contents[path]=try KubeImport.readFile(picked,limit:48000);refs[path]=picked
                        }
                    }
                    plan=try KubeImport.parse(sourceBytes,worker:worker,contents:contents)
                }
            }
            guard valid() else{throw Failure.conflict}
            let previous=Dictionary(grouping:rows.filter{!$0.bin}.compactMap(\.kube),by:\.context)
            let choice=KubeChoice()
            choice.selected=Set(plan.profiles.filter{previous[$0.context]==nil}.map(\.context))
            choice.bind=rule != nil
            let conflict=previous.filter{$0.value.count>1}.keys
            let included=plan.profiles.filter{!conflict.contains($0.context)}
            let issues=plan.issues+conflict.map{$0+" · 库中有重名上下文，请先更名"}
            let alert=NSAlert();alert.window.sharingType = .none
            alert.messageText="导入 Kubernetes"
            alert.informativeText=Caller.safe(url.path)+"\n→ "+Caller.safe(file.lastPathComponent)
            let preview=KubePreview(choice:choice,profiles:included,previous:previous.compactMapValues(\.first),issues:issues,rule:rule)
            let view=NSHostingView(rootView:preview.frame(width:496,height:310))
            view.frame=NSRect(x:0,y:0,width:496,height:310);alert.accessoryView=view
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"导入所选")
            NSApp.activate(ignoringOtherApps:true)
            edgeDialog=alert;edgeActive=true
            let result=alert.runModal()
            if session==token{edgeActive=false;edgeDialog=nil}
            guard result == .alertSecondButtonReturn else{
                if let connection{try? PipeIO.send(["error":"已取消，未导入。"],connection)}
                return
            }
            guard valid(),try KubeImport.readFile(url)==sourceBytes,
                  try refs.allSatisfy({try KubeImport.readFile($0.value,limit:48000)==contents[$0.key]}),
                  !choice.bind || (try? KubeProfile.binding())==rule else{throw Failure.conflict}
            plan.profiles=included.filter{choice.selected.contains($0.context)}
            let changes=try plan.changes(existing:rows,group:root,binding:choice.bind ? rule:nil,updates:true)
            guard !changes.isEmpty else{return reply("没有选中可导入的上下文。")}
            let ok=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<Bool,Error>) in
                do{try enqueueKube(changes){continuation.resume(returning:$0)}}
                catch{continuation.resume(throwing:error)}
            }
            let count=changes.filter{$0.row?.tool != nil}.count
            if ok{
                if approvalsLoaded{audit(.control,.done,"导入 Kubernetes 上下文",label:"Kubernetes",source:peer?.auditSource ?? "Cove",token:token)}
                reply("已保存并核对 \(changes.count) 个上下文，已绑定 \(count) 个。",ok:true)}
            else{reply("未能核对结果，请检查保存与恢复。")}
        }catch{
            reply((error as? Failure) == .conflict ? "文件、程序或密码库有变化，请重新导入。":"无法导入。请选择有效的 v1 kubeconfig 文件，最大 2 MiB。")
        }
    }
}

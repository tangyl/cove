import AppKit
import Foundation

extension Library {
    var packageReady:Bool{canMerge && !stale && !hasCloudConflict && !managingApprovals && pendingNote==nil}
    func packageError(_ error:Error)->String{
        (error as? PackageError)?.rawValue ?? (error as? Failure)?.rawValue ?? Failure.disk.rawValue
    }
    func importFiles(into row:Row?=nil,replacing info:FileInfo?=nil,prefix:String=""){
        guard packageReady else{message(PackageError.busy.rawValue);return}
        let token=session
        let panel=NSOpenPanel()
        panel.title=info != nil ? "替换文件":row==nil ? "新建文件包":"追加到文件包"
        panel.prompt="选择"
        panel.message="原件保留。目录递归导入，包含隐藏文件。单文件最多 8 MiB，每批最多 16 MiB。"
        panel.allowsMultipleSelection=info==nil;panel.canChooseDirectories=info==nil
        panel.resolvesAliases=false
        guard panel.runModal() == .OK,token==session,packageReady else{return}
        importURLs(panel.urls,into:row,replacing:info,prefix:prefix)
    }
    func importURLs(_ urls:[URL],into row:Row?=nil,replacing info:FileInfo?=nil,prefix:String=""){
        guard let first=urls.first,packageReady else{message(PackageError.busy.rawValue);return}
        let name=row?.title ?? (urls.count==1 ? first.lastPathComponent:first.lastPathComponent+" 等 \(urls.count) 项")
        let token=session
        let alert=NSAlert(),field=NSTextField(frame:NSRect(x:0,y:0,width:340,height:26))
        field.stringValue=name
        alert.messageText=row==nil ? "新建文件包":"导入到「\(name)」"
        alert.informativeText="将包含子目录和隐藏文件，保留原件。文件内容会随当前 KDBX 同步。"
        if row==nil{alert.accessoryView=field}
        if !prefix.isEmpty {alert.informativeText+="\n目标目录  "+Caller.safe(prefix)+"/"}
        alert.addButton(withTitle:"取消");alert.addButton(withTitle:"继续")
        guard alert.runModal() == .alertSecondButtonReturn,token==session,packageReady else{return}
        let title=field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty,Caller.safe(title)==title else{problem="请输入有效的文件包名称。";return}
        Task{
            do{try await addPackage(urls,row:row,title:title,prefix:info?.name ?? prefix,folder:info==nil,peer:nil)}
            catch{if token==session{problem=packageError(error)}}
        }
    }
    func approveCopy(_ action:String,details:String,peer:FileHandle?,biometric:Bool=true)async throws{
        guard packageReady,let file,let snapshot=bytes else{throw PackageError.busy}
        let token=session,caller=peer.flatMap(Caller.init)
        guard peer==nil || caller != nil else{throw PackageError.denied}
        #if TESTING
        if let peer{try PipeIO.send(["review":action,"decision":"TEST deny"],peer)}
        throw PackageError.denied
        #else
        if let peer{try PipeIO.send(["review":action,"decision":"请在 Cove 核对并使用 "+authName],peer)}
        edgeActive=true
        let allowed:Bool
        if biometric{
            let data=TouchRequest(title:action,symbol:"folder.fill",subject:Caller.safe(file.lastPathComponent),
                details:details,notice:"请核对文件和目标位置。本次授权仅有效一次。")
            allowed=await reviewWithTouch(data) == .once
        }else{
            // Unprotected removal is a confirmation, not a biometric grant.
            let alert=NSAlert()
            alert.messageText=action
            alert.informativeText="密码库  "+Caller.safe(file.lastPathComponent)+"\n请核对文件名。"
            ExecCommand.attach(details,to:alert)
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"移除")
            edgeDialog=alert;NSApp.activate(ignoringOtherApps:true)
            allowed=alert.runModal() == .alertSecondButtonReturn
        }
        guard session==token else{throw PackageError.denied}
        edgeActive=false;edgeDialog=nil
        guard allowed,packageReady,self.file==file,bytes==snapshot,peer.flatMap(Caller.init)==caller,
              (try? Store.working(file,replica))==snapshot else{throw PackageError.denied}
        #endif
    }
    @discardableResult func addPackage(_ urls:[URL],row:Row?,title:String,prefix:String,folder:Bool,peer:FileHandle?,skip:Bool=false,preview:Bool=false)async throws->String{
        guard packageReady,let file,let snapshot=bytes,row.map({rows.contains($0) && !$0.bin && $0.isFile}) ?? true else{throw PackageError.busy}
        let token=session,caller=peer.flatMap(Caller.init)
        guard peer==nil || caller != nil else{throw PackageError.denied}
        let excluded:Set<String>=skip ? Set((row?.attachments ?? []).map{$0.name.lowercased()}):[]
        let input=try await Task.detached(priority:.userInitiated){
            try FileImport.prepare(FileImport.collect(urls,vault:file,prefix:prefix,folder:folder,skipping:excluded),row:row)
        }.value
        guard session==token,packageReady,bytes==snapshot else{throw PackageError.busy}
        let existingDirs=row.map{PackageIndex($0).dirs} ?? []
        let ignored=input.filter{skip && $0.replaceID != nil}
        let batch=input.filter{!(skip && $0.replaceID != nil) && !($0.directory==true && existingDirs.contains($0.name))}
        let paths=batch.map{($0.directory==true ? "新建目录  ":$0.replaceID==nil ? "新增  ":"覆盖  ")+Caller.safe($0.name)}
        if preview{
            return (["仅预览 · 导入  "+Caller.safe(title)]+paths+ignored.map{"跳过  "+Caller.safe($0.name)}).joined(separator:"\n")
        }
        await loadApprovals()
        guard token==session,bytes==snapshot,packageReady,peer.flatMap(Caller.init)==caller else{throw PackageError.busy}
        var outcome=AuditResult.denied
        let replacing=batch.filter{$0.replaceID != nil}
        let operation="导入 \(batch.filter{$0.directory != true}.count) 个文件 · 覆盖 \(replacing.count) 个"
        var packageID=row?.id
        defer{
            if !batch.isEmpty || row==nil{audit(.files,outcome,operation,rowID:packageID,source:caller?.auditSource ?? "Cove",token:token)}
        }
        let estimated=snapshot.count+batch.reduce(0){$0+$1.data.count}
        let warning=VaultBackups.warning(estimated).map{_ in "容量提醒 · 主库 "+VaultBackups.size(snapshot.count)+"，本批原始文件 "+VaultBackups.size(estimated-snapshot.count)+"。实际以加密后大小为准，上限 64 MiB。"}
        if !replacing.isEmpty || row?.guarded==true || (peer != nil && UserDefaults.standard.bool(forKey:"approveNewImports")){
            let paths=zip(paths,batch).map{label,file in file.directory==true ? label:label+"  ·  "+String(file.digest.prefix(12))}
            let details="来源  "+(caller?.description ?? "Cove")+"\n"+urls.map{Caller.safe($0.path)}.joined(separator:"\n")+"\n目标包  "+Caller.safe(title)+"\n"+paths.joined(separator:"\n")
            try await approveCopy("导入 \(batch.count) 项，覆盖 \(replacing.count) 项",details:(warning.map{$0+"\n"} ?? "")+details,peer:peer)
        }else if let warning{
            message(warning)
            if let peer{try PipeIO.send(["review":warning,"decision":"容量提醒"],peer)}
        }
        guard session==token,packageReady,bytes==snapshot,peer.flatMap(Caller.init)==caller else{throw PackageError.denied}
        if batch.isEmpty && row != nil{return "无需写入 · 跳过 \(ignored.count) 个已有文件"}
        outcome = .failed
        let ok:Bool=await withCheckedContinuation{resume in
            perform("importFiles",name:title,ids:row.map{[$0.id]},imports:batch){resume.resume(returning:$0)}
        }
        guard ok else{if problem==Failure.vaultSize.rawValue{throw Failure.vaultSize};throw Failure.invalid}
        outcome = .done
        if packageID==nil && session==token{packageID=chosen}
        return "已写入并复核加密文件包 · 跳过 \(ignored.count) 个已有文件"
    }
    func removeMember(_ info:FileInfo,from row:Row){
        guard packageReady,rows.contains(row) else{return}
        let token=session
        Task{
            await loadApprovals()
            guard token==session,packageReady,rows.contains(row) else{return}
            do{
                try await approveCopy("从文件包移除文件？",details:Caller.safe(row.title)+"\n"+Caller.safe(info.name)+"\n原始文件不会被删除，旧版本可能仍保留在加密历史中。",peer:nil,biometric:row.guarded==true)
                guard token==session,packageReady,rows.contains(row) else{return}
                perform("removeMember",name:info.digest,ids:[row.id,info.id]){ok in
                    self.audit(.files,ok ? .done:.failed,"移除文件",rowID:row.id,token:token)
                }
            }catch{
                audit(.files,.denied,"移除文件",rowID:row.id,token:token)
                if token==session{message("已取消移除")}
            }
        }
    }
    func exportAttachment(_ info:FileInfo?,from row:Row,subfolder:String=""){
        guard packageReady else{return}
        let token=session
        let panel=NSSavePanel()
        panel.title=info==nil ? "导出文件包到新文件夹":"导出文件"
        panel.prompt="选择位置";panel.message="导出后文件不再受 Cove 保护。"
        panel.nameFieldStringValue=subfolder.isEmpty ? row.exportName(info):PackageIndex.leaf(subfolder)
        guard panel.runModal() == .OK,let dest=panel.url,session==token else{return}
        Task{
            do{try await writePackage(row,member:info,to:dest,peer:nil,subfolder:subfolder)}
            catch{if token==session{problem=packageError(error)}}
        }
    }
    @discardableResult func writePackage(_ row:Row,member:FileInfo?,to destination:URL,peer:FileHandle?,subfolder:String="",skip:Bool=false,preview:Bool=false)async throws->String{
        guard packageReady,let worker=workerURL,let file,let snapshot=bytes,row.isFile,!row.bin,rows.contains(row) else{throw PackageError.busy}
        let token=session,caller=peer.flatMap(Caller.init)
        guard peer==nil || caller != nil else{throw PackageError.denied}
        var outcome=AuditResult.blocked,operation="导出文件",record = !preview
        if !preview{
            await loadApprovals()
            guard token==session,packageReady,bytes==snapshot,peer.flatMap(Caller.init)==caller else{throw PackageError.busy}
        }
        defer{if record{audit(.files,outcome,operation,rowID:row.id,source:caller?.auditSource ?? "Cove",token:token)}}
        if !preview && paused(.files){throw PackageError.paused}
        let plan=try ExportPlan(row,member:member,subfolder:subfolder,destination:destination,vault:file,skip:skip)
        if preview{return "仅预览 · 导出\n"+plan.lines}
        record = !plan.empty
        outcome = .denied
        operation=(plan.dest.existing != nil && !skip ? "覆盖并导出":"导出")+" \(plan.files.count) 个文件"
        if plan.empty && row.guarded != true{return "无需写入 · 跳过 \(plan.skipped.count) 个已有文件"}
        let details="来源  "+(caller?.description ?? "Cove")+"\n文件包  "+Caller.safe(row.title+"/"+subfolder)+"\n"+plan.lines
        try await approveCopy(plan.dest.existing != nil && !skip ? "覆盖目标文件并导出明文":"导出 \(plan.files.count) 个明文文件",details:details,peer:peer)
        guard session==token,packageReady,bytes==snapshot else{throw PackageError.denied}
        if plan.empty{return "无需写入 · 跳过 \(plan.skipped.count) 个已有文件"}
        outcome = .failed
        let req=Request(op:member==nil ? "exportPackage":"exportFile",password:password,blob:snapshot,name:member?.name,ids:[row.id])
        busy=true;progress="正在校验附件…";problem=""
        defer{if session==token{busy=false}}
        let copy=replica
        let contents=try await Task.detached(priority:.userInitiated){
            guard try Store.working(file,copy)==snapshot else{throw Failure.conflict}
            let result=try Store.run(req,worker:worker)
            if let member,let data=result.attachment{return [member.id:data]}
            guard let all=result.contents else{throw Failure.verify}
            return all
        }.value
        guard session==token,opened,bytes==snapshot,peer.flatMap(Caller.init)==caller else{throw PackageError.denied}
        guard !paused(.files) else{outcome = .blocked;throw PackageError.paused}
        try plan.publish(contents)
        outcome = .done
        message("已导出明文副本")
        return "已导出并核对 \(plan.files.count) 个文件 · 跳过 \(plan.skipped.count) 个已有文件"
    }
    func copyPackage(_ query:Msg,_ h:FileHandle)async{
        do{
            guard packageReady,!managingBackups,NSApp?.modalWindow==nil,NSApp?.mainWindow?.attachedSheet==nil,let src=query["source"],let dst=query["target"] else{throw PackageError.busy}
            let op=try PackageCopy(src,dst),row=try op.find(rows)
            let recursive=query["recursive"]=="yes",skip=query["skip"]=="yes",preview=query["preview"]=="yes"
            if preview,let row,row.guarded==true{
                let token=session,caller=Caller(h)
                try await authorizeListing(row,h)
                guard caller != nil,Caller(h)==caller,token==session,packageReady,rows.contains(row) else{throw PackageError.denied}
            }
            let result:String
            var dir:ObjCBool=false
            let exists=FileManager.default.fileExists(atPath:op.local.path,isDirectory:&dir)
            if op.exporting {
                guard let row else{throw PackageError.missing}
                let file=row.attachments?.first{$0.name==op.member}
                guard op.member.isEmpty || file != nil || recursive else{throw PackageError.missing}
                guard file != nil || recursive else{throw PackageError.recursive}
                let subfolder=file==nil ? op.member:""
                let leaf=subfolder.split(separator:"/").last.map(String.init) ?? row.exportName(file)
                let target=dir.boolValue ? op.local.appendingPathComponent(leaf):op.local
                result=try await writePackage(row,member:file,to:target,peer:h,subfolder:subfolder,skip:skip,preview:preview)
            }else{
                guard exists else{throw Failure.disk}
                guard recursive || !dir.boolValue else{throw PackageError.recursive}
                result=try await addPackage([op.local],row:row,title:row?.title ?? op.package,prefix:op.member,folder:op.folder,peer:h,skip:skip,preview:preview)
            }
            try await VaultCLI.reply(result,h)
        }catch{try? PipeIO.send(["error":packageError(error)],h)}
    }
}
extension Row {
    func exportName(_ member:FileInfo?)->String{
        let name=member.map{String($0.name.split(separator:"/").last ?? "file")} ?? title
        return PackageCopy.safe(name) && !name.contains("/") ? name:"Cove-"+id
    }
}

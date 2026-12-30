import AppKit

/// Local paired files only. Candidate names come from public files. No search
/// outside the selected directory, no recursion and no symlink traversal.
struct SSHBatch:Equatable {
    var additions=[Row]()
    var duplicates=0
    var rejected=0
    var verified=0
    var total:Int{additions.count+duplicates+rejected}
    init(directory:URL,existing:[Row],group:String)throws{
        var statDir=stat()
        guard directory.isFileURL,lstat(directory.path,&statDir)==0,
              statDir.st_mode & S_IFMT==S_IFDIR,statDir.st_uid==getuid(),
              statDir.st_mode & 0o022==0 else{throw SSHImportError.file}
        let fs=FileManager.default
        let live=existing.filter{!$0.bin && $0.kind=="SSH 密钥"}
        var seen=Set(live.compactMap{$0.sshInfo?.fingerprint})
        let candidates=try fs.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .filter{$0.pathExtension=="pub"}.sorted{$0.lastPathComponent<$1.lastPathComponent}
        let unavailable:Set<String>=["config","authorized_keys","authorized_keys2","known_hosts","known_hosts.old","environment","rc"]
        for pub in candidates{
            let url=pub.deletingPathExtension(),name=url.lastPathComponent
            var info=stat()
            guard !unavailable.contains(name),!name.isEmpty,name != "." && name != "..",
                  url.appendingPathExtension("pub")==pub,lstat(url.path,&info)==0 else{continue}
            guard info.st_mode & S_IFMT==S_IFREG,info.st_uid==getuid(),info.st_nlink==1,
                  Caller.safe(name)==name,!name.uppercased().contains("{REF:"),
                  lstat(pub.path,&info)==0,info.st_mode & S_IFMT==S_IFREG,info.st_uid==getuid(),
                  let pair=try? SSHKeyPair.load(url),let key=KeyInfo(pair.secret) else{rejected+=1;continue}
            guard seen.insert(key.fingerprint).inserted else{
                duplicates+=1
                if live.contains(where:{$0.tool==nil && $0.secret.utf8.elementsEqual(pair.secret.utf8) &&
                    $0.sshPublicKey==pair.publicKey}){verified+=1}
                continue
            }
            let row=Row(group:group,title:name,secret:pair.secret,kind:"SSH 密钥",sshPublicKey:pair.publicKey)
            additions.append(row)
        }
    }
}

extension Library {
    var canImportSSH:Bool {
        packageReady && !managingBackups && !showWorkspace && !duplicatesOpen && !batchOpen &&
        reviewPanel==nil && !checking && creation==nil && !groups.isEmpty
    }

    /// Snapshot all pairs before asking. A second check at submission rejects
    /// changes in the directory or vault. One staged batch, one verified save.
    func enqueueSSH(_ plan:SSHBatch,from folder:URL,complete:@escaping(Bool)->Void)throws{
        guard canImportSSH,let file,let worker=workerURL,let bytes,let group=groups.first?.id,
              !plan.additions.isEmpty,try Store.working(file,replica)==bytes,
              try SSHBatch(directory:folder,existing:rows,group:group)==plan else{throw Failure.conflict}
        let run=SaveRun(self,file:file,worker:worker,previous:bytes)
        let changes=plan.additions.map{key in
            Mutation(op:"edit",row:key,newID:UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased())
        }
        try run.stage(changes)
        let token=session
        run.callbacks.append{[weak self] saved in
            guard let self,saved,self.opened,self.session==token,self.file==file else{complete(false);return}
            let valid=changes.allSatisfy{change in
                guard let key=change.row,let item=self.rows.first(where:{$0.id==change.newID}) else{return false}
                return item.kind=="SSH 密钥" && !item.bin && item.tool==nil &&
                       item.secret.utf8.elementsEqual(key.secret.utf8) && item.sshPublicKey==key.sshPublicKey &&
                       item.sshInfo?.fingerprint==key.sshInfo?.fingerprint
            }
            if valid{self.filter("ssh");self.chosen=changes.first?.newID ?? ""}
            complete(valid)
        }
        startQueue(run)
    }

    func reviewSSHImport(){
        guard canImportSSH,let file,let group=groups.first?.id,NSApp.modalWindow==nil else{return}
        let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh",isDirectory:true)
        let token=session
        do{
            let plan=try SSHBatch(directory:folder,existing:rows,group:group)
            let count=plan.additions.count
            let alert=NSAlert()
            alert.window.sharingType = .none
            alert.messageText="核对本机 SSH 密钥对"
            let summary="新增 \(count) 对 · 已有 \(plan.duplicates) 对 · 跳过 \(plan.rejected) 对"
            let verified="公私钥与源文件一致且未授权代理 · \(plan.verified) 对"
            let names=plan.additions.prefix(8).map{$0.title+"  ·  "+($0.sshInfo?.algorithm ?? "")}
            let extra=count>8 ? ["另有 \(count-8) 对"]:[]
            alert.informativeText=(["~/.ssh → "+Caller.safe(file.lastPathComponent),summary,verified] + names + extra +
                ["仅导入同名 .pub 配对的密钥。保留原件，不开启代理。私钥将随当前加密库同步。"]).joined(separator:"\n")
            alert.addButton(withTitle:count>0 ? "取消":"完成")
            if count>0{alert.addButton(withTitle:"导入 \(count) 对")}
            edgeActive=true;edgeDialog=alert
            let result=alert.runModal()
            guard session==token else{return}
            edgeDialog=nil;edgeActive=false
            guard count>0,result == .alertSecondButtonReturn,self.file==file else{return}
            try enqueueSSH(plan,from:folder){[weak self] ok in
                guard let self,self.session==token else{return}
                if ok{self.message("已保存并核对 \(count) 对 SSH 密钥")}
                else if self.problem.isEmpty{self.problem="未能确认 SSH 密钥导入结果，请检查保存与恢复。"}
            }
        }catch{problem=(error as? SSHImportError)?.rawValue ?? (error as? Failure)?.rawValue ?? "无法读取本机密钥对，请检查 ~/.ssh 和密码库状态。"}
    }
}

import AppKit
import CryptoKit

/// One authenticated origin, one submitted account and one KDBX snapshot.
/// This object never joins the main Library or the normal editing session.
final class LockedSave {
    let origin:String,file:URL,input:BrowserSubmission
    let matches:[Row],shared:Set<String>
    let disk:ApprovalDisk
    private let previous:Data,root:String,password:String,worker:URL,runtime:VaultSession
    private var journal:ApprovalBook
    private var consumed=false
    deinit{runtime.close();disk.finish()}

    init(origin:String,file:URL,worker:URL,password:String,input:BrowserSubmission)throws{
        guard httpsOrigin(origin)==origin,BrowserSubmission.validAccount(input.account) else{throw Failure.invalid}
        self.origin=origin;self.file=file;self.worker=worker;self.password=password;self.input=input
        let previous=try Store.readForAccess(file)
        let runtime=try VaultSession(worker)
        let db=try runtime.request(Request(op:"open",password:password,blob:previous))
        guard let root=db.groups.first?.id,!root.isEmpty else{throw Failure.invalid}
        try Task.checkCancellation()
        self.root=root;self.runtime=runtime;self.previous=previous
        matches=BrowserSubmission.matches(db.rows,origin:origin,account:input.account)
        shared=Set(db.rows.filter{!$0.bin && !$0.ref.isEmpty}.map(\.ref))
        let disk=ApprovalDisk(file)
        do{
            let journal=try disk.load(password:password,worker:worker)
            guard !disk.needsRecovery,try Store.readForAccess(file)==previous else{throw Failure.conflict}
            try Task.checkCancellation()
            self.disk=disk;self.journal=journal
        }catch{disk.finish();throw error}
    }

    private func record(_ action:String,_ outcome:AuditResult,id:String?=nil)throws{
        journal.record(origin,action,"Microsoft Edge","",area:.browser,result:outcome,rowID:id)
        try disk.save(journal)
    }
    func cancel(){
        guard !consumed else{return}
        consumed=true
        try? record("取消锁定时保存",.denied)
    }
    // A missing index means create. It must never enable a duplicate entry
    // when an exact match exists, or redirect an edit through a reference.
    func target(_ index:Int?)throws->Row{
        if let index{
            guard matches.indices.contains(index) else{throw Failure.invalid}
            let row=matches[index]
            guard !row.id.isEmpty,row.ref.isEmpty,!row.secret.uppercased().contains("{REF:"),
                  row.isolated != true,row.tool==nil,row.loginDomains?.valid != false,
                  BrowserPolicy.matches(row,origin,prepare:true) else{throw Failure.referenced}
            return row
        }
        guard matches.isEmpty,let host=URL(string:origin)?.host else{throw Failure.invalid}
        return Row(group:root,title:host,user:input.account,url:origin)
    }
    func unchanged(_ index:Int?)throws->Bool{
        guard !consumed else{throw Failure.invalid}
        let row=try target(index)
        guard !row.id.isEmpty,row.secret.utf8.elementsEqual(input.password.utf8) else{return false}
        guard try Store.readForAccess(file)==previous else{throw Failure.conflict}
        consumed=true
        try record("已有相同记录",.done,id:row.id)
        return true
    }
    func commit(_ index:Int?,backupDir:URL,check:()throws->Void)throws{
        guard !consumed else{throw Failure.invalid}
        consumed=true
        var pending:UUID?
        do{
            try check()
            var row=try target(index)
            guard !row.secret.utf8.elementsEqual(input.password.utf8),try Store.readForAccess(file)==previous else{throw Failure.conflict}
            let newID=row.id.isEmpty ? UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased():nil
            let id=newID ?? row.id
            row.secret=input.password
            let mutation=Mutation(op:"edit",row:row,newID:newID)
            let local=try LocalStore.open(file:file,rootID:root,password:password,worker:worker)
            try check()
            try record(newID==nil ? "锁定时核准更新 · 待写入":"锁定时核准新增 · 待写入",.allowed,id:id)
            pending=journal.events.first?.id
            let logID=UUID()
            defer{try? local.retire(logID,kind:"edits")}
            try local.record(logID,basis:Data(SHA256.hash(data:previous)),operations:[mutation],original:previous)
            try check()
            let result=try runtime.request(Request(op:"queue",password:password,blob:previous,changes:[mutation]))
            guard let data=result.blob,let saved=result.rows.first(where:{$0.id==id}),
                  BrowserPolicy.matches(saved,origin,prepare:true),
                  BrowserPolicy.account(saved,result.rows)?.utf8.elementsEqual(input.account.utf8)==true,
                  saved.secret.utf8.elementsEqual(input.password.utf8) else{throw Failure.verify}
            try check()
            try Store.commit(data,at:file,previous:previous,backupDir:backupDir,beforeReplace:check)
            if let copy=VaultReplica.forFile(file){
                // The cloud write has already succeeded. A failed mirror is
                // reconciled on the next open and must never cause a retry.
                try? copy.seed(data,replacing:VaultReplica.Snapshot(base:previous,pending:nil))
            }
            journal.events.removeAll{$0.id==pending}
            try? record(newID==nil ? "锁定时更新密码":"锁定时保存登录",.done,id:id)
        }catch{
            if let pending{journal.events.removeAll{$0.id==pending}}
            try? record("锁定时写入未完成",.failed)
            throw error
        }
    }
}

extension Library {
    /// Both save paths require a second, origin-bound frame from the signed
    /// native host. Wait for it before opening any database or arming Touch ID.
    func lockedBrowserInput(_ origin:String,_ peer:FileHandle,submission:BrowserSubmission?,
                            current:()->Bool)async throws->BrowserSubmission{
        guard let file,current(),browserInFront else{throw Failure.conflict}
        func ask(_ title:String,_ info:String,_ view:NSView?,_ action:String)async->Bool{
            guard current(),browserInFront else{return false}
            return await browserPrompt(title,origin:origin,vault:Caller.safe(file.lastPathComponent),
                                       info:info,view:view,action:action,connection:peer)
        }
        let input:BrowserSubmission?
        if submission != nil{
            input=nil
            try PipeIO.send(["origin":origin,"status":"ready"],peer)
        }else{
            input=await browserInput(origin,submission:nil,ask:ask)
            guard let input,current(),browserInFront else{throw Failure.conflict}
            try PipeIO.send(["origin":origin,"account":input.account,"password":input.password],peer)
        }
        let limit=ProcessInfo.processInfo.systemUptime+(submission==nil ? 180:15)
        let reply=try await Task.detached{
            var timeout=timeval(tv_sec:submission==nil ? 180:15,tv_usec:0)
            guard setsockopt(peer.fileDescriptor,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout.size(ofValue:timeout)))==0 else{throw Failure.invalid}
            return try PipeIO.read(peer)
        }.value
        guard reply==["origin":origin,"action":"confirm"],ProcessInfo.processInfo.systemUptime<limit,
              current(),browserInFront else{throw Failure.conflict}
        if let input{return input}
        guard let submission,let value=await browserInput(origin,submission:submission,ask:ask),
              current(),browserInFront else{throw Failure.conflict}
        return value
    }

    func confirmLockedSave(_ edit:LockedSave,_ peer:FileHandle,deadline:TimeInterval,
                           current:()->Bool)async throws{
        defer{edit.cancel()}
        func confirm(_ title:String,_ info:String,_ extra:NSView?,_ action:String)async->Bool{
            guard current(),browserInFront else{return false}
            let ok=await browserPrompt(title,origin:edit.origin,vault:Caller.safe(edit.file.lastPathComponent),
                                       info:info,view:extra,action:action,connection:peer)
            return ok && current() && browserInFront
        }
        guard current(),browserInFront else{throw Failure.conflict}
        var index=edit.matches.indices.first
        if edit.matches.count>1{
            let menu=BrowserSubmission.menu(edit.matches,all:edit.matches)
            menu.insertItem(withTitle:"请选择要更新的条目…",at:0)
            menu.selectItem(at:0)
            guard await confirm("选择要更新的条目","相同网址和账号有多条记录，请选择一条。",menu,"继续"),
                  edit.matches.indices.contains(menu.indexOfSelectedItem-1) else{throw CancellationError()}
            index=menu.indexOfSelectedItem-1
        }
        let target=try edit.target(index)
        if try edit.unchanged(index){
            try PipeIO.send(["status":"已有相同记录"],peer)
            return
        }
        let shared=target.linked || edit.shared.contains(target.id)
        let info="账号 · "+Caller.safe(edit.input.account)+"\n条目 · "+Caller.safe(target.label) +
            "\n请确认网站已接受新密码。"+(shared ? "\n此条目由多个网站或账号共用，保存会同时影响它们。":"")
        guard await confirm(index==nil ? "保存到 KDBX？":"更新 KDBX 密码？",info,nil,index==nil ? "确认保存":"确认更新") else{throw CancellationError()}
        let backup=backupDirectory
        let write=Task.detached(priority:.userInitiated){[index] in
            try edit.commit(index,backupDir:backup){
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime<deadline,LocalLink.waiting(peer) else{throw Failure.conflict}
                try LocalLink.verify(peer.fileDescriptor)
            }
        }
        browserWrite=write
        var committed=false
        defer{
            browserWrite=nil
            if quitWaiting{
                quitWaiting=false
                if committed{DispatchQueue.main.async{NSApp.terminate(nil)}}
            }
        }
        try await withTaskCancellationHandler{try await write.value}onCancel:{write.cancel()}
        committed=true
        try PipeIO.send(["status":index==nil ? "已保存到 Cove · KDBX":"密码已更新 · KDBX"],peer)
    }
}

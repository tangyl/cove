import Foundation

/// Only matching logins survive preparation. The main Library never receives
/// a password, database session, or a list of rows from a one-shot fill.
final class LockedFill {
    private struct Login{let account,secret:String}
    private let file:URL,bytes:Data,origin:String
    private let logins:[String:Login]
    let options:[FillOption]
    let disk:ApprovalDisk
    private var book:ApprovalBook
    private var consumed=false
    deinit{disk.finish()}

    init(origin:String,file:URL,worker:URL,password:String)throws{
        guard httpsOrigin(origin)==origin else{throw Failure.invalid}
        self.origin=origin;self.file=file
        let snapshot=try Store.readForAccess(file)
        bytes=snapshot
        let rows=try Store.run(Request(op:"open",password:password,blob:snapshot),worker:worker).rows
        try Task.checkCancellation()
        let options=FillOption.options(rows,all:rows,origin:origin)
        var matches=[String:Login]()
        for choice in options{
            guard let row=rows.first(where:{$0.id==choice.id}),matches[row.id]==nil,
                  BrowserPolicy.matches(row,origin),
                  let source=BrowserPolicy.source(row,rows),!source.secret.isEmpty,
                  let account=BrowserPolicy.account(row,rows) else{throw Failure.invalid}
            matches[row.id]=Login(account:account,secret:source.secret)
        }
        self.options=options
        logins=matches
        let disk=ApprovalDisk(file)
        do{
            let book=try disk.load(password:password,worker:worker)
            guard !disk.needsRecovery,try Store.readForAccess(file)==snapshot else{throw Failure.conflict}
            try Task.checkCancellation()
            self.disk=disk;self.book=book
        }catch{disk.finish();throw error}
    }

    private func log(_ status:AuditResult,_ action:String,_ id:String?=nil)throws{
        book.record(origin,action,"Microsoft Edge","",area:.browser,result:status,rowID:id)
        try disk.save(book)
    }
    func decline(){
        guard !consumed else{return}
        consumed=true
        if options.isEmpty{try? log(.blocked,"锁定时没有有效匹配")}
        else{try? log(.denied,"已取消本次填充")}
    }
    /// A nil choice is accepted ONLY for the one exact match. Check both the
    /// browser and the vault again after the journal's verified write.
    func deliver(_ selection:String?,to peer:FileHandle,valid:()->Bool)throws{
        guard !consumed else{throw Failure.invalid}
        consumed=true
        var pending:UUID?
        do{
            guard let id=selection ?? FillOption.directID(options),let login=logins[id],
                  let option=options.first(where:{$0.id==id}),valid(),LocalLink.waiting(peer),
                  try Store.readForAccess(file)==bytes else{throw Failure.conflict}
            try log(.allowed,"锁定时核准填充 · 待交付",id)
            pending=book.events.first?.id
            guard valid(),LocalLink.waiting(peer),try Store.readForAccess(file)==bytes else{throw Failure.conflict}
            try PipeIO.send(["origin":origin,"account":login.account,"password":login.secret],peer)
            book.events.removeAll{$0.id==pending}
            try? log(.done,option.pattern==nil ? "锁定时填充一次 · 精确匹配":"锁定时填充一次 · 泛域名",id)
        }catch{
            if let pending{book.events.removeAll{$0.id==pending}}
            try? log(.failed,"锁定时填充未完成")
            throw error
        }
    }
}

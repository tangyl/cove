import Foundation
import CryptoKit
import Darwin

// A separate, device-local KDBX protects the random journal key. The previous
// Keychain-backed journal has a different path and is never probed or imported.
final class ApprovalDisk {
    let binding:Data,location:URL,keyFile:URL
    private var key:SymmetricKey?
    private var session:ApprovalSession?
    private var current:Data?
    private var unverified:Data?
    private(set) var needsRecovery=false
    private var verified=false
    #if TESTING
    var failBeforeWrite=false
    var failBeforeReadback=false
    #endif
    init(_ file:URL){
        binding=TouchRecord.binding(file)
        #if TESTING
        let base=file.deletingLastPathComponent().appendingPathComponent(".test-local-approvals")
        #else
        let base=URL.applicationSupportDirectory.appendingPathComponent("Cove2/LocalApprovals")
        #endif
        let folder=base.appendingPathComponent(binding.map{String(format:"%02x",$0)}.joined())
        location=folder.appendingPathComponent("journal.dat")
        keyFile=folder.appendingPathComponent("local.kdbx")
    }
    private func unlock(password:String,worker:URL)throws->SymmetricKey{
        try Self.localKey(password:password,worker:worker,binding:binding,keyFile:keyFile,location:location,name:"Cove Local Approval Key v2")
    }
    static func localKey(password:String,worker:URL,binding:Data,keyFile:URL,location:URL,name:String)throws->SymmetricKey{
        let fm=FileManager.default
        let response:Response
        let session=try VaultSession(worker)
        defer{session.close()}
        if fm.fileExists(atPath:keyFile.path){
            let data=try Store.read(keyFile)
            response=try session.request(Request(op:"open",password:password,blob:data))
        }else{
            guard !fm.fileExists(atPath:location.path) else{throw Failure.verify}
            var folder=location.deletingLastPathComponent()
            try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var flags=URLResourceValues();flags.isExcludedFromBackup=true
            try folder.setResourceValues(flags)
            let db=try session.request(Request(op:"create",password:password))
            guard let group=db.groups.first?.id,let blob=db.blob else{throw Failure.verify}
            let random=SymmetricKey(size:.bits256).withUnsafeBytes{Data($0).base64EncodedString()}
            let item=Row(group:group,title:name,user:binding.base64EncodedString(),secret:random,kind:"LocalKey")
            response=try session.request(Request(op:"edit",password:password,blob:blob,row:item))
            guard let sealed=response.blob,response.rows.first?.secret==random else{throw Failure.verify}
            try Store.commit(sealed,at:keyFile,previous:nil)
        }
        guard response.rows.count==1,let row=response.rows.first,!row.bin,row.kind=="LocalKey",
              row.title==name,row.user==binding.base64EncodedString(),
              let data=Data(base64Encoded:row.secret),data.count==32 else{throw Failure.verify}
        return SymmetricKey(data:data)
    }
    // Serialise access across app processes. A read-only inspection in the
    // test suite must never mark a session clean or enable automatic approval.
    func load(password:String,worker:URL)throws->ApprovalBook{
        guard session==nil else{throw Failure.conflict}
        let value=try unlock(password:password,worker:worker)
        let lock=try ApprovalSession(folder:location.deletingLastPathComponent())
        let original=try journal()
        var book=try original.map{try ApprovalBook.read($0,key:value,binding:binding)} ?? ApprovalBook()
        try lock.mark(true)
        session=lock
        current=original
        key=value
        needsRecovery=lock.interrupted && !book.grants.isEmpty
        if needsRecovery {
            // Keep the old journal encrypted on disk until explicit confirmation.
            // No stale grant is ever published, even to another in-process reader.
            book.grants.removeAll()
        }else if book.needsRewrite {
            try save(book)
        }
        verified = !needsRecovery
        return book
    }

    private func journal()throws->Data?{
        var info=stat()
        if lstat(location.path,&info) != 0 {
            guard errno==ENOENT else{throw Failure.disk}
            return nil
        }
        return try Store.read(location)
    }

    private func persist(_ book:ApprovalBook)throws{
        verified=false
        guard session != nil,let key,FileManager.default.fileExists(atPath:keyFile.path) else{throw Failure.verify}
        let previous=try journal()
        guard previous==current || (unverified != nil && previous==unverified) else{throw Failure.conflict}
        let data=try book.sealed(key,binding:binding)
        #if TESTING
        if failBeforeWrite{throw Failure.disk}
        #endif
        try data.write(to:location,options:.atomic)
        unverified=data
        let fd=open(location.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else{throw Failure.disk}
        defer{close(fd)}
        guard fchmod(fd,0o600)==0,fsync(fd)==0 else{throw Failure.disk}
        #if TESTING
        if failBeforeReadback{throw Failure.verify}
        #endif
        guard let saved=try journal(),saved==data else{throw Failure.verify}
        let readback=try ApprovalBook.read(saved,key:key,binding:binding)
        guard readback.grants.map({$0.id})==book.grants.filter({$0.scope == .permanent}).map({$0.id}),
              readback.events.map({$0.id})==book.events.map({$0.id}) else{throw Failure.verify}
        current=data
        unverified=nil
        verified=true
    }
    func save(_ book:ApprovalBook)throws{
        guard !needsRecovery else{throw Failure.verify}
        try persist(book)
    }
    func discardInterruptedGrants(_ book:ApprovalBook)throws{
        guard needsRecovery,book.grants.isEmpty else{throw Failure.verify}
        try persist(book)
        needsRecovery=false
    }
    func finish(){
        if verified && !needsRecovery {try? session?.mark(false)}
        session=nil
        key=nil
        current=nil
        unverified=nil
        verified=false
    }
    func reset()throws{
        let folder=location.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath:folder.path) else{return}
        if session==nil{session=try ApprovalSession(folder:folder)}
        verified=false
        try session?.mark(true)
        for url in [location,keyFile] where FileManager.default.fileExists(atPath:url.path){
            try FileManager.default.removeItem(at:url)
        }
        guard try journal()==nil,!FileManager.default.fileExists(atPath:keyFile.path) else{throw Failure.verify}
        needsRecovery=false
        verified=true
        finish()
    }
    #if TESTING
    func inspect(password:String,worker:URL)throws->ApprovalBook{
        let value=try unlock(password:password,worker:worker)
        return try journal().map{try ApprovalBook.read($0,key:value,binding:binding)} ?? ApprovalBook()
    }
    #endif
}

import AppKit
import CryptoKit

// The key container is independent of approvals and never goes to iCloud.
struct EditorSnapshot:Codable,Equatable {
    var row:Row
    var tags:String,urls:String,domains:[String],excluded:String
    var server:ServerInfo,config:Credential,auth:String,source:String
    init(_ row:Row) {
        self.row=row
        tags=row.tags.filter{$0 != "Favorite"}.joined(separator:", ")
        urls=row.links.joined(separator:"\n")
        domains=row.loginDomains?.include ?? [""]
        excluded=row.loginDomains?.exclude.joined(separator:"\n") ?? ""
        server=row.server ?? ServerInfo();config=row.api
        auth = !server.keyID.isEmpty ? "SSH 密钥":row.isServer && !row.ref.isEmpty ? "关联账号":"密码"
        source=row.ref
    }
}
struct LocalActivity:Codable {
    var recent=[String]()
    var issued=[String:Date]()
    var since=Date()
    var saved:Date?
}
struct PendingItem:Identifiable {
    let id:UUID,kind:String,date:Date
}
struct ChangeLog:Codable {
    let basis:Data
    let operations:[Mutation]
}
struct LocalStore {
    let root:URL,binding:Data,key:SymmetricKey
    static func location(_ file:URL,_ rootID:String)throws->(URL,Data){
        guard !rootID.isEmpty else{throw Failure.invalid}
        let context=Data("Cove.Local.v1".utf8)+TouchRecord.binding(file)+Data(rootID.utf8)
        let binding=Data(SHA256.hash(data:context))
        #if TESTING
        let base=file.deletingLastPathComponent().appendingPathComponent(".test-local")
        #else
        let base=URL.applicationSupportDirectory.appendingPathComponent("Cove2/Workspace")
        #endif
        let root=base.appendingPathComponent(binding.map{String(format:"%02x",$0)}.joined())
        return (root,binding)
    }
    static func open(file:URL,rootID:String,password:String,worker:URL)throws->LocalStore{
        let (root,binding)=try location(file,rootID)
        let fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard root.resolvingSymlinksInPath().path==root.standardizedFileURL.path,
              (try root.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true else{throw Failure.disk}
        let container=root.appendingPathComponent("local.kdbx")
        if !fm.fileExists(atPath:container.path),try fm.contentsOfDirectory(atPath:root.path).contains(where:{$0.hasSuffix(".sealed")}){throw Failure.verify}
        let key=try ApprovalDisk.localKey(password:password,worker:worker,binding:binding,keyFile:container,location:root.appendingPathComponent("activity.sealed"),name:"Cove Workspace v1")
        return LocalStore(root:root,binding:binding,key:key)
    }
    // Only called after explicit confirmation. The previous key, logs and
    // drafts remain together and are never overwritten by the new profile.
    static func startFresh(file:URL,rootID:String,password:String,worker:URL)throws->LocalStore{
        let (root,_)=try location(file,rootID)
        let fm=FileManager.default
        guard root.resolvingSymlinksInPath().path==root.standardizedFileURL.path,
              try root.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true else{throw Failure.disk}
        let archive=root.appendingPathExtension("archive-"+UUID().uuidString)
        try fm.moveItem(at:root,to:archive)
        do{return try open(file:file,rootID:rootID,password:password,worker:worker)}
        catch{
            if fm.fileExists(atPath:root.path){try? fm.moveItem(at:root,to:root.appendingPathExtension("incomplete-"+UUID().uuidString))}
            try? fm.moveItem(at:archive,to:root)
            throw error
        }
    }
    func url(_ name:String)->URL{root.appendingPathComponent(name)}
    private func write(_ data:Data,_ name:String)throws{
        guard data.count<=VaultBackups.limit else{throw Failure.vaultSize}
        let dst=url(name)
        try data.write(to:dst,options:.atomic)
        let handle=try FileHandle(forWritingTo:dst)
        defer{try? handle.close()}
        try handle.synchronize()
    }
    func seal<T:Encodable>(_ object:T,_ name:String)throws{
        let raw=try JSONEncoder().encode(object)
        guard let box=try AES.GCM.seal(raw,using:key,authenticating:binding+Data(name.utf8)).combined else{throw Failure.verify}
        try write(box,name)
    }
    func read<T:Decodable>(_ name:String,as:T.Type)throws->T{
        let file=url(name)
        try Store.trusted(file)
        let data=try AES.GCM.open(AES.GCM.SealedBox(combined:Data(contentsOf:file)),using:key,authenticating:binding+Data(name.utf8))
        return try JSONDecoder().decode(T.self,from:data)
    }
    func pending()throws->[PendingItem]{
        try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.contentModificationDateKey]).compactMap{file -> PendingItem? in
            let parts=file.lastPathComponent.split(separator:".")
            guard parts.count==3,parts[2]=="sealed",["edits","draft"].contains(parts[1]),
                  let id=UUID(uuidString:String(parts[0])) else{return nil}
            let date=try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate ?? .distantPast
            return PendingItem(id:id,kind:String(parts[1]),date:date)
        }.sorted{$0.date>$1.date}
    }
    func record(_ id:UUID,basis:Data,operations:[Mutation],original:Data?)throws{
        if let original{try write(original,id.uuidString+".base")}
        try seal(ChangeLog(basis:basis,operations:operations),id.uuidString+".edits.sealed")
    }
    func materialize(_ id:UUID,password:String,worker:URL)throws->URL{
        let name=id.uuidString
        let log=try read(name+".edits.sealed",as:ChangeLog.self)
        let original=try Store.read(url(name+".base"))
        guard Data(SHA256.hash(data:original))==log.basis,!log.operations.isEmpty else{throw Failure.verify}
        let req=Request(op:"queue",password:password,blob:original,changes:log.operations)
        guard let copy=try Store.run(req,worker:worker).blob else{throw Failure.verify}
        try write(copy,name+".kdbx")
        return url(name+".kdbx")
    }
    func retire(_ id:UUID,kind:String)throws{
        let fm=FileManager.default
        for ext in kind=="draft" ? [".draft.sealed"]:[".edits.sealed",".base",".kdbx"] {
            let file=url(id.uuidString+ext)
            if fm.fileExists(atPath:file.path){try fm.removeItem(at:file)}
        }
    }
}

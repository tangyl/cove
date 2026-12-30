import Foundation
import CryptoKit

struct BackupDifference:Decodable,Identifiable {
    let id,title,kind,state:String
}
struct BackupItem:Identifiable,Equatable {
    let url:URL,date:Date,size:Int,number:UInt64,manual:Bool
    var id:URL{url}
}
struct VaultBackups {
    let root:URL,file:URL
    var key:String {SHA256.hash(data:Data(file.path.utf8)).prefix(8).map{String(format:"%02x",$0)}.joined()}
    var folder:URL{root.appendingPathComponent(key)}
    var preference:String{"rotate."+key}
    var automatic:Bool{UserDefaults.standard.bool(forKey:preference)}
    static let limit=64*1024*1024
    static func warning(_ n:Int)->String? {
        if n*10>=limit*9{return "主库已用 90% 以上，请预留保存和合并空间"}
        if n*4>=limit*3{return "主库已用 75% 以上，建议检查附件和历史版本"}
        return nil
    }
    static func size(_ n:Int)->String{String(format:"%.2f MiB",Double(n)/1048576)}
    func safe(_ url:URL)throws {
        guard url.standardizedFileURL.path==url.resolvingSymlinksInPath().standardizedFileURL.path else{throw Failure.disk}
    }
    private func metadata(_ url:URL,manual:Bool)->BackupItem?{
        var s=stat()
        guard lstat(url.path,&s)==0,s.st_mode & S_IFMT == S_IFREG,s.st_nlink==1,s.st_uid==getuid(),
              s.st_size>0,url.pathExtension=="kdbx" else{return nil}
        let date=Date(timeIntervalSince1970:Double(s.st_mtimespec.tv_sec)+Double(s.st_mtimespec.tv_nsec)/1e9)
        return BackupItem(url:url,date:date,size:Int(s.st_size),number:s.st_ino,manual:manual)
    }
    func list()throws->[BackupItem]{
        let fm=FileManager.default
        var result=[BackupItem]()
        for dir in [folder,folder.appendingPathComponent("Manual"),formatFolder]{
            let manual=dir.path != folder.path
            guard fm.fileExists(atPath:dir.path) else{continue}
            try safe(dir)
            for url in try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil){
                guard let item=metadata(url,manual:manual) else{continue}
                result.append(item)
            }
        }
        return result.sorted{$0.date==$1.date ? $0.url.path>$1.url.path:$0.date>$1.date}
    }
    func snapshot(_ bytes:Data,replica:VaultReplica?=nil)throws {
        guard try Store.working(file,replica)==bytes else{throw Failure.conflict}
        let dir=folder.appendingPathComponent("Manual")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try safe(dir)
        let url=dir.appendingPathComponent(UUID().uuidString+".kdbx")
        try bytes.write(to:url,options:.withoutOverwriting)
        guard try Data(contentsOf:url)==bytes else{throw Failure.verify}
    }
    // Only automatic snapshots with a Cove timestamp and UUID are eligible.
    func candidates(_ history:[BackupItem],now:Date=Date())->[BackupItem]{
        let cal=Calendar.current
        let day=now.addingTimeInterval(-86400)
        let month=cal.date(byAdding:.day,value:-30,to:now)!
        let year=cal.date(byAdding:.month,value:-12,to:now)!
        var days=Set<DateComponents>(),months=Set<DateComponents>(),keepLatest=true
        var pending=[BackupItem]()
        for item in history.sorted(by:{$0.date>$1.date}){
            let name=item.url.lastPathComponent
            guard !item.manual,item.url.deletingLastPathComponent().path==folder.path,
                  name.range(of:#"^\d{4}-\d\d-\d\dT\d\d-\d\d-\d\dZ-[A-F0-9-]{36}\.kdbx$"#,options:.regularExpression) != nil,
                  UUID(uuidString:String(name.dropFirst(21).prefix(36))) != nil else{continue}
            if keepLatest{keepLatest=false;continue}
            if item.date>=day{continue}
            if item.date>=month,days.insert(cal.dateComponents([.year,.month,.day],from:item.date)).inserted{continue}
            if item.date<month,item.date>=year,months.insert(cal.dateComponents([.year,.month],from:item.date)).inserted{continue}
            pending.append(item)
        }
        return pending
    }
    func rotate(_ preview:[BackupItem])throws{
        let eligible=candidates(try list())
        let current=Dictionary(uniqueKeysWithValues:eligible.map{($0.url,$0)})
        guard preview.allSatisfy({current[$0.url]==$0}) else{throw Failure.conflict}
        for item in preview{
            try safe(item.url)
            guard metadata(item.url,manual:false)==item else{throw Failure.conflict}
            try FileManager.default.trashItem(at:item.url,resultingItemURL:nil)
        }
    }
}

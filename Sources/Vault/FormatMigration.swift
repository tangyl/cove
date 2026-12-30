import Foundation
import CryptoKit

struct MigrationReport:Decodable {
    let revisions:Int,binaries:Int
}

enum MigrationIssue:String,Error {
    case cloud="请等 iCloud 上传和下载都完成，再重新检查同步。"
    case backup="无法建立或复核本机加密备份，请检查备份目录和磁盘空间。"
    case changed="当前库与升级时不一致，或原件已变化。请从备份列表进行恢复演练。"
    case locked="本次操作已取消。"
    case readback="写入后无法确认磁盘内容。已保留本机原件，请重新打开密码库并检查备份。"
}

extension BackupItem {
    var formatLabel:String? {
        guard url.deletingLastPathComponent().lastPathComponent=="Format" else{return nil}
        return url.lastPathComponent.hasPrefix("upgrade-") ? "升级前":"回滚前"
    }
}

extension VaultBackups {
    var formatFolder:URL{folder.appendingPathComponent("Format")}

    // Bind the encrypted snapshots by digest without storing any vault metadata.
    // The preimage is discoverable even after a crash, without a mutable pointer.
    static func digest(_ bytes:Data)->String {
        SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
    }
    func rollbackPoint(in items:[BackupItem],for bytes:Data)->BackupItem? {
        let prefix="upgrade-"+Self.digest(bytes)+"-"
        return items.first{$0.url.deletingLastPathComponent().standardizedFileURL.path==formatFolder.standardizedFileURL.path &&
            $0.url.lastPathComponent.hasPrefix(prefix) && $0.manual}
    }
    func original(_ item:BackupItem,current:Data)throws->Data {
        guard rollbackPoint(in:[item],for:current)==item,try list().contains(item) else{throw MigrationIssue.changed}
        let data=try Store.read(item.url)
        guard item.url.lastPathComponent.hasPrefix("upgrade-"+Self.digest(current)+"-"+Self.digest(data)+"-"),
              try list().contains(item) else{throw MigrationIssue.changed}
        return data
    }
    func keepOriginal(_ bytes:Data,replacement:Data,rollback:Bool)throws{
        let fm=FileManager.default,dir=formatFolder
        let prefix=rollback ? "rollback-":"upgrade-"
        let name=prefix+Self.digest(replacement)+"-"+Self.digest(bytes)+"-"+UUID().uuidString+".kdbx"
        let dst=dir.appendingPathComponent(name)
        do{
            try safe(folder)
            try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try safe(dir)
            let fd=open(dst.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard fd>=0 else{throw MigrationIssue.backup}
            let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            try handle.write(contentsOf:bytes)
            try handle.synchronize()
            try handle.close()
            try safe(dst)
            guard try Data(contentsOf:dst)==bytes else{throw MigrationIssue.backup}
        }catch{throw MigrationIssue.backup}
    }
}

struct FormatMigration {
    private init(archive:VaultBackups,source:Data,rollback:BackupItem?,result:Response){
        self.archive=archive;self.source=source;self.rollback=rollback;self.result=result
    }
    let archive:VaultBackups,source:Data,rollback:BackupItem?
    let result:Response
    static func checkCloud(_ url:URL)throws{
        let v=try URL(fileURLWithPath:url.path).resourceValues(forKeys:[.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsUploadingKey,.ubiquitousItemIsUploadedKey,.ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemUploadingErrorKey])
        if v.isUbiquitousItem==true {
            guard v.ubiquitousItemDownloadingStatus == .current,v.ubiquitousItemIsUploaded==true,
                v.ubiquitousItemIsUploading != true,v.ubiquitousItemDownloadingError==nil,
                v.ubiquitousItemUploadingError==nil else{throw MigrationIssue.cloud}
        }
    }
    static func prepare(archive:VaultBackups,source:Data,rollback:BackupItem?,password:String,worker:URL)throws->Self {
        try checkCloud(archive.file)
        guard try Store.read(archive.file)==source else{throw Failure.conflict}
        let original=try rollback.map{try archive.original($0,current:source)}
        let request=Request(op:rollback==nil ? "upgrade41":"rollback41",password:password,blob:source,other:original)
        let result=try Store.run(request,worker:worker)
        guard let blob=result.blob,!blob.isEmpty,blob != source,blob.count<=VaultBackups.limit,
              result.migration != nil,result.checked==result.rows.count,!result.groups.isEmpty else{throw Failure.verify}
        if let original {
            guard blob==original,["3.1","4.0"].contains(result.version) else{throw Failure.verify}
        }else if result.version != "4.1"{throw Failure.verify}
        return Self(archive:archive,source:source,rollback:rollback,result:result)
    }
    func commit()throws {
        try Task.checkCancellation()
        guard let target=result.blob else{throw Failure.verify}
        if let rollback,try archive.original(rollback,current:source) != target{throw MigrationIssue.changed}
        try Store.commit(target,at:archive.file,previous:source,backupDir:archive.root,
                         formatChange:rollback==nil ? .upgrade:.rollback)
    }
}

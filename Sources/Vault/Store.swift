import AppKit

enum Failure:String,Error {
    case memberPath="路径不可用。请检查同名文件、目录及目标位置。"
    case importSize="请选择普通文件，单个不超过 8 MiB，每批不超过 16 MiB。请勿选择主库、符号链接或含冒号的文件名。"
    case vaultSize="加密后超过 64 MiB 的库容量上限。请减少文件数量或使用独立备份。"
    case unrelated="两份文件不属于同一密码库，已停止合并。"
    case noCopy="未找到可读取的 iCloud 冲突版本。也可选择同一密码库的其他 KDBX 副本。"
    case mergeCloud="请先合并 iCloud 冲突版本，再合并其他副本。"
    case runtime="无法启动本机读写组件。请检查 Homebrew Node.js。"
    case bad="主密码不正确，或该库还需要密钥文件。"
    case invalid="无法处理这个库或修改。请检查文件格式、条目和分组名称。"
    case verify="保存后复核未通过，原库保持不变。"
    case conflict="磁盘文件已变化或存在同步冲突。已停止写入，请锁定并重新打开最新版本。"
    case referenced="其他条目还在引用这条记录，请先解除引用。"
    case disk="文件读写失败，请检查访问权限、可用空间或 iCloud 下载状态。"
}
enum Store {
    #if TESTING
    static let backups=FileManager.default.temporaryDirectory.appendingPathComponent("CoveTest-"+UUID().uuidString)
    #else
    static let backups=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Cove2/Backups")
    #endif
    static func trusted(_ url:URL,allowConflict:Bool=false)throws {
        let v=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey,.ubiquitousItemHasUnresolvedConflictsKey])
        guard v.isRegularFile==true,v.isSymbolicLink != true,(v.fileSize ?? 0)<=64*1024*1024 else {throw Failure.disk}
        if allowConflict{return}
        if v.ubiquitousItemHasUnresolvedConflicts==true || !(NSFileVersion.unresolvedConflictVersionsOfItem(at:url) ?? []).isEmpty {throw Failure.conflict}
    }
    static func read(_ url:URL,allowConflict:Bool=false)throws->Data {
        var err:NSError?,result:Result<Data,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&err){u in
            result=Result {try trusted(u,allowConflict:allowConflict);return try Data(contentsOf:u)}
        }
        guard let result else {throw Failure.disk}
        return try result.get()
    }
    static func run(_ req:Request,worker:URL)throws->Response {
        let session=try VaultSession(worker)
        defer{session.close()}
        return try session.request(req)
    }
    static func keepBackup(_ previous:Data,at url:URL,backupDir:URL)throws{
        let fm=FileManager.default
        let folder=VaultBackups(root:backupDir,file:url).folder
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let name=ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")+"-"+UUID().uuidString+".kdbx"
        let copy=folder.appendingPathComponent(name)
        try previous.write(to:copy,options:.withoutOverwriting)
        guard try Data(contentsOf:copy)==previous else {throw Failure.conflict}
    }
    enum FormatChange {case upgrade,rollback}
    static func commit(_ data:Data,at url:URL,previous:Data?,backupDir:URL=backups,formatChange:FormatChange?=nil,beforeReplace:()throws->Void={})throws {
        guard data.count<=64*1024*1024 else{throw Failure.vaultSize}
        var err:NSError?,result:Result<Void,Error>?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&err){u in
            result=Result {
                let fm=FileManager.default
                if let previous {
                    try trusted(u)
                    guard try Data(contentsOf:u)==previous else {throw Failure.conflict}
                    if let formatChange {
                        try FormatMigration.checkCloud(u)
                        try VaultBackups(root:backupDir,file:url).keepOriginal(previous,replacement:data,rollback:formatChange == .rollback)
                        try trusted(u)
                        try FormatMigration.checkCloud(u)
                    }else{
                        try keepBackup(previous,at:url,backupDir:backupDir)
                    }
                    guard try Data(contentsOf:u)==previous else{throw Failure.conflict}
                    if formatChange != nil {try Task.checkCancellation()}
                    try beforeReplace()
                    try data.write(to:u,options:.atomic)
                }else{
                    guard !fm.fileExists(atPath:u.path) else {throw Failure.conflict}
                    try data.write(to:u,options:.withoutOverwriting)
                }
                guard (try? Data(contentsOf:u))==data else {
                    if formatChange != nil {throw MigrationIssue.readback}
                    throw Failure.disk
                }
            }
        }
        guard let result else {throw Failure.disk}
        try result.get()
        let archive=VaultBackups(root:backupDir,file:url)
        if formatChange==nil && previous != nil && archive.automatic {
            do{
                let pending=archive.candidates(try archive.list())
                if !pending.isEmpty{try archive.rotate(pending)}
                UserDefaults.standard.removeObject(forKey:archive.preference+".failed")
            }catch{UserDefaults.standard.set(true,forKey:archive.preference+".failed")}
        }
    }
}

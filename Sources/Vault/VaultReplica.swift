import Foundation
import CryptoKit

/// Only encrypted, byte-for-byte KDBX images live here. Never use the local
/// filenames for Touch ID, PIN, audit, shortcut ownership or backup identity.
struct VaultReplica:Equatable {
    let file:URL,root:URL
    var base:URL{root.appendingPathComponent("synced.kdbx")}
    var pending:URL{root.appendingPathComponent("pending.kdbx")}
    struct Snapshot:Equatable {
        let base:Data
        let pending:Data?
        var current:Data{pending ?? base}
        enum Action { case equal,push,pull,merge }
        func action(remote:Data)->Action{
            if remote==current{return .equal}
            if pending==nil{return .pull}
            return remote==base ? .push:.merge
        }
    }
    static func forFile(_ file:URL)->Self?{
        let path=file.standardizedFileURL.path
        #if TESTING
        guard file.lastPathComponent.hasPrefix("simulated-cloud-") else{return nil}
        let folder=file.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(".replicas")
        #else
        // Never issue a file-provider query here. Even a metadata request can
        // stall the login window when the other Mac is offline.
        let home=FileManager.default.homeDirectoryForCurrentUser.path
        guard path.hasPrefix(home+"/Library/Mobile Documents/") else{return nil}
        let folder=URL.applicationSupportDirectory.appendingPathComponent("Cove2/Replicas")
        #endif
        let hash=SHA256.hash(data:Data(path.utf8)).map{String(format:"%02x",$0)}.joined()
        return Self(file:file,root:folder.appendingPathComponent(hash,isDirectory:true))
    }
    /// Serialize local compare-and-swap only. Never keep this lock while
    /// waiting for NSFileCoordinator, an iCloud download, or the KDBX worker.
    private func exclusive<T>(_ body:()throws->T) throws ->T {
        let fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard root.resolvingSymlinksInPath().path==root.standardizedFileURL.path else{throw Failure.disk}
        let fd=open(root.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw Failure.disk}
        defer{close(fd)}
        var meta=stat()
        guard fstat(fd,&meta)==0,meta.st_uid==getuid(),meta.st_mode & 0o077==0,
              flock(fd,LOCK_EX)==0 else{throw Failure.disk}
        defer{flock(fd,LOCK_UN)}
        var directory=root,flags=URLResourceValues()
        flags.isExcludedFromBackup=true
        try directory.setResourceValues(flags)
        return try body()
    }
    private func load(_ url:URL)throws->Data?{
        let fd=open(url.path,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC)
        if fd<0 && errno==ENOENT{return nil}
        guard fd>=0 else{throw Failure.disk}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT==S_IFREG,info.st_uid==getuid(),
              info.st_mode & 0o077==0,info.st_nlink==1,info.st_size>0,info.st_size<=VaultBackups.limit,
              let data=try handle.read(upToCount:VaultBackups.limit+1),data.count==info.st_size else{throw Failure.disk}
        return data
    }
    private func store(_ data:Data,_ url:URL)throws{
        guard !data.isEmpty,data.count<=VaultBackups.limit else{throw Failure.vaultSize}
        let temp=root.appendingPathComponent(UUID().uuidString+".tmp")
        let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{throw Failure.disk}
        defer{unlink(temp.path)}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        try handle.write(contentsOf:data)
        try handle.synchronize()
        guard try load(temp)==data,rename(temp.path,url.path)==0,try load(url)==data else{throw Failure.verify}
    }
    private func readLocked()throws->Snapshot?{
        let edits=try load(pending)
        guard let saved=try load(base) else{
            guard edits==nil else{throw Failure.conflict}
            return nil
        }
        return Snapshot(base:saved,pending:edits)
    }
    func read()throws->Snapshot?{try exclusive{try readLocked()}}
    func seed(_ data:Data,replacing old:Snapshot?=nil)throws{
        try exclusive{
            guard old?.pending==nil,try readLocked()==old else{throw Failure.conflict}
            try store(data,base)
        }
    }
    func save(_ data:Data,previous:Data,backups:URL)throws{
        try exclusive{
            guard let current=try readLocked(),current.current==previous else{throw Failure.conflict}
            if current.pending != nil{try Store.keepBackup(previous,at:file,backupDir:backups)}
            try store(data,pending)
        }
    }
    /// Advance the basis even if a newer local edit was queued during upload.
    /// A crash between the two operations is repaired by the equality check.
    func acknowledge(_ image:Data,from snapshot:Snapshot)throws{
        try exclusive{
            guard let live=try readLocked(),live.base==snapshot.base,
                  snapshot.pending != nil,live.pending != nil else{throw Failure.conflict}
            if image != snapshot.current{
                // After a merge, a crash must not turn the pre-merge working
                // copy into a new edit on top of the merged cloud revision.
                guard live.pending==snapshot.pending else{throw Failure.conflict}
                try store(image,pending)
            }
            if live.base != image{try store(image,base)}
            if live.pending==snapshot.pending{
                guard unlink(pending.path)==0 else{throw Failure.disk}
            }
        }
    }
    func publish(_ image:Snapshot,backups:URL)throws{
        guard let data=image.pending else{throw Failure.conflict}
        try Store.commit(data,at:file,previous:image.base,backupDir:backups,beforeReplace:{
            guard try read()==image else{throw Failure.conflict}
        })
        try acknowledge(data,from:image)
    }
    var hasBase:Bool{
        var info=stat()
        return lstat(base.path,&info)==0
    }
    var hasPending:Bool{
        var info=stat()
        return lstat(pending.path,&info)==0 || errno != ENOENT
    }
    func current()throws->Data{
        guard let data=try read()?.current else{throw Failure.disk}
        return data
    }
    func status(_ stamp:Date?=nil)->CloudStatus{
        #if TESTING
        if !FileManager.default.fileExists(atPath:file.path){return CloudStatus(text:"云端不可用",available:false)}
        return CloudStatus.check(file,stamp,false)
        #else
        guard (try? file.resourceValues(forKeys:[.isUbiquitousItemKey]).isUbiquitousItem)==true else{
            return CloudStatus(text:"等待 iCloud 文件",available:false)
        }
        var state=CloudStatus.check(file,stamp,false)
        if state.available{
            let v=try? file.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey,.ubiquitousItemUploadingErrorKey])
            if v?.ubiquitousItemDownloadingStatus != .current || v?.ubiquitousItemUploadingError != nil{
                state.available=false
            }
        }
        return state
        #endif
    }
}

extension Store {
    static func working(_ file:URL,_ replica:VaultReplica?)throws->Data{
        if let replica{return try replica.current()}
        return try read(file)
    }
    static func saveWorking(_ data:Data,at file:URL,previous:Data?,backupDir:URL,replica:VaultReplica?)throws{
        if let replica,let previous{
            try replica.save(data,previous:previous,backups:backupDir)
        }else{try commit(data,at:file,previous:previous,backupDir:backupDir)}
    }
    // A cached unlock is never authority to release a credential to a caller.
    static func readForAccess(_ file:URL)throws->Data{
        if let replica=VaultReplica.forFile(file){
            guard !replica.hasPending,replica.status().available else{throw Failure.conflict}
        }
        return try read(file)
    }
}

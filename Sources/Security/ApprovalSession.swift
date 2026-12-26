import Foundation
import Darwin

/// A per-vault interlock established *before* any remembered grant becomes usable.
/// On ENOSPC or a read-only filesystem we cannot rely on creating a flag after
/// a failed revocation. A normal close clears the flag only after verified writes.
final class ApprovalSession {
    private let fd:Int32
    let interrupted:Bool

    init(folder:URL)throws {
        let file=folder.appendingPathComponent("session.state")
        let handle=open(file.path,O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_EXLOCK,0o600)
        guard handle >= 0 else{throw Failure.disk}
        var info=stat(),byte:UInt8=1
        guard fstat(handle,&info)==0,info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink==1,info.st_uid==getuid() else{close(handle);throw Failure.disk}
        let count=pread(handle,&byte,1,0)
        guard count >= 0 else{close(handle);throw Failure.disk}
        interrupted=info.st_size != 0 && (info.st_size != 1 || count != 1 || byte != 0)
        fd=handle
    }

    func mark(_ active:Bool)throws {
        var byte:UInt8=active ? 1:0
        guard pwrite(fd,&byte,1,0)==1,ftruncate(fd,1)==0,fsync(fd)==0 else{throw Failure.disk}
    }
    deinit{close(fd)}
}

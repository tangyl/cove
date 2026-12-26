import Foundation

// One plan feeds both --dry-run and the native approval window. No directory
// is created until the snapshot, caller and biometric approval are rechecked.
struct ExportPlan {
    let dest:PackageDestination
    let files:[FileInfo],folders:[String],skipped:[String]
    var merging:Bool{dest.whole && dest.existing != nil}
    var empty:Bool{files.isEmpty && folders.isEmpty && dest.existing != nil}
    var lines:String{
        let action = !dest.whole && dest.existing != nil ? "覆盖  ":"新增  "
        let lines=folders.map{"新建目录  "+Caller.safe($0)+"/"}+files.map{action+Caller.safe($0.name)}+skipped.map{"跳过  "+Caller.safe($0)}
        return (["目标  "+Caller.safe(dest.url.path)]+lines).joined(separator:"\n")
    }
    init(_ row:Row,member:FileInfo?,subfolder:String,destination:URL,vault:URL,skip:Bool)throws{
        let tree=PackageIndex(row)
        guard subfolder.isEmpty || (member==nil && tree.dirs.contains(subfolder)) else{throw PackageError.missing}
        let target=try PackageDestination(destination,whole:member==nil,vault:vault,noClobber:skip)
        dest=target
        let prefix=subfolder.isEmpty ? "":subfolder+"/"
        var pending=[FileInfo](),ignored=[String](),dirs=[String]()
        let candidates=member.map{[$0]} ?? (row.attachments ?? []).filter{prefix.isEmpty || $0.name.hasPrefix(prefix)}
        if member==nil{
            for name in tree.dirs.sorted() where prefix.isEmpty || name.hasPrefix(prefix){
                let relative=String(name.dropFirst(prefix.count))
                guard PackageCopy.safe(relative) else{throw PackageError.path}
                if target.existing != nil,try target.present(relative,directory:true){continue}
                dirs.append(relative)
            }
        }
        for var file in candidates{
            file.name=String(file.name.dropFirst(prefix.count))
            guard PackageCopy.safe(file.name) else{throw PackageError.path}
            if skip,target.existing != nil,try !target.whole || target.present(file.name,directory:false){
                ignored.append(file.name)
            }else{pending.append(file)}
        }
        files=pending;skipped=ignored;folders=dirs
    }
    func publish(_ contents:[String:Data])throws{
        if empty{return}
        if !merging{try dest.publish(files,contents:contents,directories:folders);return}
        for file in files{
            guard let data=contents[file.id] else{throw Failure.verify}
            try file.verify(data)
        }
        // Use directory handles throughout. An intervening symlink must not redirect
        // plaintext, and a file created while approval is pending is never replaced.
        for folder in folders{
            let fd=try dest.directory(folder,create:true)
            close(fd)
        }
        for file in files{
            let fd=try dest.directory(PackageIndex.parent(file.name),create:false)
            defer{close(fd)}
            let tmp=".cove-"+UUID().uuidString
            let out=openat(fd,tmp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard out>=0 else{throw Failure.disk}
            defer{unlinkat(fd,tmp,0)}
            let handle=FileHandle(fileDescriptor:out,closeOnDealloc:true)
            try handle.write(contentsOf:contents[file.id]!)
            try handle.synchronize();try handle.close()
            guard renameatx_np(fd,tmp,fd,PackageIndex.leaf(file.name),UInt32(RENAME_EXCL))==0 else{throw PackageError.destination}
        }
    }
}

extension PackageDestination {
    func directory(_ relative:String,create:Bool)throws->Int32{
        guard whole,let existing,relative.isEmpty || PackageCopy.safe(relative) else{throw PackageError.destination}
        let flags=O_RDONLY|O_NOFOLLOW|O_DIRECTORY|O_CLOEXEC
        var fd=open(url.path,flags),s=stat()
        guard fd>=0 else{throw PackageError.destination}
        do{
            guard fstat(fd,&s)==0,s.st_dev==existing.st_dev,s.st_ino==existing.st_ino else{throw PackageError.destination}
            for part in relative.split(separator:"/").map(String.init){
                if create && mkdirat(fd,part,0o700) != 0 && errno != EEXIST{throw Failure.disk}
                let child=openat(fd,part,flags)
                guard child>=0 else{throw PackageError.destination}
                close(fd);fd=child
            }
            return fd
        }catch{close(fd);throw error}
    }
    func present(_ relative:String,directory:Bool)throws->Bool{
        let root=try self.directory("",create:false)
        var fd=root
        defer{close(fd)}
        let parts=relative.split(separator:"/").map(String.init)
        for (i,part) in parts.enumerated(){
            var s=stat()
            if fstatat(fd,part,&s,AT_SYMLINK_NOFOLLOW) != 0{
                if errno==ENOENT{return false}
                throw PackageError.destination
            }
            let last=i==parts.count-1
            guard s.st_mode & S_IFMT == (last && !directory ? S_IFREG:S_IFDIR) else{throw PackageError.destination}
            if last{return true}
            let child=openat(fd,part,O_RDONLY|O_NOFOLLOW|O_DIRECTORY|O_CLOEXEC)
            guard child>=0 else{throw PackageError.destination}
            close(fd);fd=child
        }
        throw PackageError.path
    }
}

import AppKit
import Foundation

enum PackageError:String,Error {
    case recursive="拷贝目录或整个文件包请使用 cove cp -r。"
    case path="请检查相对路径、文件名和目录。不能使用符号链接、路径回退或同批重复路径。"
    case missing="找不到唯一的文件包或文件。同名文件包请用详情中的 @ID。"
    case destination="目标不安全或已变化。整包导出请使用新文件夹，不能覆盖已有文件夹或密码库。"
    case paused="授权中心已暂停文件导出。"
    case denied="本次操作未获批准或请求状态已改变。"
    case busy="请先解锁 Cove，完成编辑、保存和冲突处理后再试。"
    case limit="文件包导入上限为每批 16 MiB，单文件 8 MiB。请选择普通文件或目录。"
}
struct PackageCopy {
    let exporting:Bool
    let package:String
    let member:String
    let local:URL
    let folder:Bool
    static func safe(_ name:String)->Bool{
        !name.isEmpty && name.utf8.count<4096 && Caller.safe(name)==name &&
        name.split(separator:"/",omittingEmptySubsequences:false).allSatisfy{
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") && $0.utf8.count<=255
        }
    }
    init(_ source:String,_ target:String)throws{
        let prefix="cove://"
        exporting=source.hasPrefix(prefix)
        guard exporting != target.hasPrefix(prefix) else{throw PackageError.path}
        let remote=String((exporting ? source:target).dropFirst(prefix.count))
        let path=exporting ? target:source
        guard path.hasPrefix("/"),Caller.safe(path)==path else{throw PackageError.path}
        let clean=remote.hasSuffix("/") ? String(remote.dropLast()):remote
        guard Self.safe(clean) else{throw PackageError.path}
        let parts=clean.split(separator:"/",maxSplits:1)
        package=String(parts[0]);member=parts.count>1 ? String(parts[1]):""
        guard package==package.trimmingCharacters(in:.whitespacesAndNewlines) else{throw PackageError.path}
        local=URL(fileURLWithPath:path).standardizedFileURL
        folder=remote.hasSuffix("/")
    }
    func find(_ rows:[Row])throws->Row?{
        let matches=rows.filter{$0.isFile && !$0.bin && (package.hasPrefix("@") ? "@"+$0.id==package:$0.title==package)}
        guard matches.count<=1, !matches.isEmpty || (!exporting && !package.hasPrefix("@")) else{throw PackageError.missing}
        guard matches.first?.isolated != true else{throw PackageError.missing}
        return matches.first
    }

}
extension FileImport {
    static func collect(_ urls:[URL],vault:URL,prefix:String="",folder:Bool=false,skipping:Set<String>=[])throws->[FileImport]{
        var skipped=[FileImport]()
        var paths=[URL](),names=[String](),unique=Set<String>(),dirs=[FileImport]()
        func visit(_ url:URL,_ name:String)throws{
            let v=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey])
            guard v.isSymbolicLink != true, name.isEmpty || PackageCopy.safe(name) else{throw PackageError.path}
            if v.isDirectory==true {
                if !name.isEmpty{dirs.append(FileImport(name:name,data:Data(),digest:"",directory:true))}
                for child in try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil).sorted(by:{$0.path<$1.path}){
                    if child.lastPathComponent==".DS_Store"{continue}
                    try visit(child,name.isEmpty ? child.lastPathComponent:name+"/"+child.lastPathComponent)
                }
            }else{
                guard v.isRegularFile==true,PackageCopy.safe(name),unique.insert(name.lowercased()).inserted else{throw PackageError.path}
                if skipping.contains(name.lowercased()){skipped.append(FileImport(name:name,data:Data(),digest:""));return}
                paths.append(url);names.append(name)
            }
        }
        for url in urls {
            let dir=try url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true
            let name:String
            if dir && urls.count==1{name=prefix}
            else if !prefix.isEmpty{name=folder ? prefix+"/"+url.lastPathComponent:prefix}
            else{name=url.lastPathComponent}
            try visit(url,name)
        }
        guard !urls.isEmpty else{throw PackageError.limit}
        var files=try read(paths,vault:vault)
        for i in files.indices{files[i].name=names[i]}
        return files+dirs+skipped
    }
    static func prepare(_ input:[FileImport],row:Row?)throws->[FileImport]{
        var batch=input
        let dirs=Set((row.map{PackageIndex($0).dirs} ?? []).map{$0.lowercased()})
        for i in batch.indices{
            let key=batch[i].name.lowercased()
            if batch[i].directory==true{
                guard !(row?.attachments ?? []).contains(where:{key==$0.name.lowercased() || key.hasPrefix($0.name.lowercased()+"/")}) else{throw PackageError.path}
                continue
            }
            guard !dirs.contains(key) else{throw PackageError.path}
            for old in row?.attachments ?? []{
                let path=old.name.lowercased()
                if path==key{
                    batch[i].replaceID=old.id;batch[i].previous=old.digest
                }else if path.hasPrefix(key+"/") || key.hasPrefix(path+"/"){throw PackageError.path}
            }
        }
        return batch
    }
}

// Freeze destination identity before prompting. Publish from a private sibling,
// with exclusive creation for new destinations and no directory replacement.
struct PackageDestination {
    let url:URL,whole:Bool
    let existing:stat?
    init(_ url:URL,whole:Bool,vault:URL,noClobber:Bool=false)throws{
        let fm=FileManager.default
        let parent=url.deletingLastPathComponent().resolvingSymlinksInPath()
        let target=parent.appendingPathComponent(url.lastPathComponent)
        guard PackageCopy.safe(url.lastPathComponent),target.path != vault.resolvingSymlinksInPath().path,
              try parent.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true else{throw PackageError.destination}
        var info=stat()
        if lstat(target.path,&info)==0{
            if noClobber {
                guard info.st_mode & S_IFMT == (whole ? S_IFDIR:S_IFREG) else{throw PackageError.destination}
            }else{
                guard !whole,target.pathExtension.lowercased() != "kdbx",info.st_mode & S_IFMT == S_IFREG,info.st_nlink==1,
                  info.st_uid==getuid(),!fm.isExecutableFile(atPath:target.path) else{throw PackageError.destination}
            }
            existing=info
        }else{guard errno==ENOENT else{throw PackageError.destination};existing=nil}
        self.url=target;self.whole=whole
    }
    func publish(_ files:[FileInfo],contents:[String:Data],directories:[String]=[])throws{
        guard whole || files.count==1 else{throw PackageError.missing}
        let parent=url.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path==parent.path else{throw PackageError.destination}
        let fm=FileManager.default
        let staging=parent.appendingPathComponent(".cove-"+UUID().uuidString)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:staging)}
        let single=staging.appendingPathComponent("item")
        if whole{
            for folder in directories{
                guard PackageCopy.safe(folder) else{throw PackageError.path}
                try fm.createDirectory(at:staging.appendingPathComponent(folder),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            }
        }
        for file in files{
            guard PackageCopy.safe(file.name),let data=contents[file.id] else{throw Failure.verify}
            let dest=whole ? staging.appendingPathComponent(file.name):single
            if whole{try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])}
            try file.write(data,to:dest)
        }
        if let old=existing{
            var now=stat()
            guard lstat(url.path,&now)==0,now.st_dev==old.st_dev,now.st_ino==old.st_ino,
                  now.st_ctimespec.tv_sec==old.st_ctimespec.tv_sec,now.st_ctimespec.tv_nsec==old.st_ctimespec.tv_nsec,
                  rename(single.path,url.path)==0 else{throw PackageError.destination}
        }else{
            guard renamex_np((whole ? staging:single).path,url.path,UInt32(RENAME_EXCL))==0 else{throw PackageError.destination}
        }
    }
}

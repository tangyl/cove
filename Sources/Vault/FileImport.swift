import AppKit
import CryptoKit

struct FileInfo:Codable,Equatable {
    let id:String
    var name:String
    let size:Int,digest:String,version:Int
    var summary:String{ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.file)+" · "+name}
    static func hash(_ data:Data)->String{SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    func verify(_ data:Data)throws{
        guard data.count==size,Self.hash(data)==digest else{throw Failure.verify}
    }
    func write(_ data:Data,to url:URL)throws{
        try verify(data)
        let fd=open(url.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600)
        guard fd>=0 else{throw Failure.disk}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try file.write(contentsOf:data)
        try file.synchronize()
        try file.close()
    }
}
struct FileImport:Encodable {
    var name:String
    let data:Data,digest:String
    var replaceID:String?,previous:String?,directory:Bool?
    static func read(_ urls:[URL],vault:URL)throws->[Self]{
        var left=16*1024*1024
        let limit=8*1024*1024
        let original=try vault.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier
        return try urls.map{url in
            let name=url.lastPathComponent
            let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileResourceIdentifierKey])
            guard url.isFileURL,v.isRegularFile==true,v.isSymbolicLink != true,
                  original?.isEqual(v.fileResourceIdentifier)==false,
                  !name.contains(":"),Caller.safe(name)==name else{throw Failure.importSize}
            let fd=open(url.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
            guard fd>=0 else{throw Failure.disk}
            let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer{try? file.close()}
            var before=stat(),after=stat()
            guard fstat(fd,&before)==0,before.st_mode & S_IFMT == S_IFREG,
                  before.st_size>=0,before.st_size<=min(left,limit) else{throw Failure.importSize}
            let data=try file.read(upToCount:Int(before.st_size)+1) ?? Data()
            guard data.count==before.st_size,
                  fstat(fd,&after)==0,after.st_size==before.st_size,
                  after.st_mtimespec.tv_sec==before.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec==before.st_mtimespec.tv_nsec else{throw Failure.importSize}
            left-=data.count
            return Self(name:name,data:data,digest:FileInfo.hash(data))
        }
    }
}

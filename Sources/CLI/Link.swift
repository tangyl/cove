import Foundation
import Security
typealias Msg=[String:String]
enum LinkError:Error {case refused,closed}
struct PipeIO {
    static func read(_ handle:FileHandle,limit:Int=4096)throws->Msg {
        func exact(_ n:Int)throws->Data{
            var data=Data()
            while data.count<n {
                guard let piece=try handle.read(upToCount:n-data.count),!piece.isEmpty else{throw LinkError.closed}
                data.append(piece)
            }
            return data
        }
        let length=Int(try exact(4).withUnsafeBytes{$0.loadUnaligned(as:UInt32.self)}.littleEndian)
        guard length>0,length<=limit else{throw LinkError.refused}
        return try JSONDecoder().decode(Msg.self,from:exact(length))
    }
    static func send(_ msg:Msg,_ handle:FileHandle)throws{
        let payload=try JSONEncoder().encode(msg)
        guard payload.count<=65536 else{throw LinkError.refused}
        var n=UInt32(payload.count).littleEndian
        var d=withUnsafeBytes(of:&n){Data($0)};d.append(payload)
        try handle.write(contentsOf:d)
    }
}
// Both sides use the very same hardened, locally signed executable.
enum LocalLink {
    static let file=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Cove2/Browser.sock")
    static func hash(_ code:SecCode)->Data? {
        var sc:SecStaticCode?,info:CFDictionary?
        guard SecCodeCopyStaticCode(code,[],&sc)==errSecSuccess,let sc,
              SecCodeCopySigningInformation(sc,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let d=(info as? [String:Any])?[kSecCodeInfoUnique as String] as? Data,!d.isEmpty else{return nil}
        return d
    }
    // While the server is waiting for approval the client sends no more
    // frames. EOF, unexpected input or socket errors must cancel the panel.
    static func waiting(_ client:FileHandle)->Bool{
        var byte:UInt8=0
        return recv(client.fileDescriptor,&byte,1,MSG_PEEK|MSG_DONTWAIT)<0 && errno==EAGAIN
    }
    static func verify(_ fd:Int32)throws{
        var peer=audit_token_t(),n=socklen_t(MemoryLayout<audit_token_t>.size)
        var uid:uid_t=0,gid:gid_t=0
        guard getpeereid(fd,&uid,&gid)==0,uid==getuid(),getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&peer,&n)==0 else{throw LinkError.refused}
        let attrs=[kSecGuestAttributeAudit as String:Data(bytes:&peer,count:Int(n))] as CFDictionary
        var me:SecCode?,other:SecCode?
        guard SecCodeCopySelf([], &me)==0,let me,let expected=hash(me),
              SecCodeCopyGuestWithAttributes(nil,attrs,[],&other)==0,let other,
              SecCodeCheckValidity(other,[],nil)==0,hash(other)==expected else{throw LinkError.refused}
        var tv=timeval(tv_sec:200,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,socklen_t(MemoryLayout.size(ofValue:tv)))
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&tv,socklen_t(MemoryLayout.size(ofValue:tv)))
    }
    static func link(_ url:URL=file,listenMode:Bool=false)throws->FileHandle {
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else{throw LinkError.closed}
        let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        _=fcntl(fd,F_SETFD,FD_CLOEXEC)
        var a=sockaddr_un();a.sun_family=sa_family_t(AF_UNIX)
        let bytes=Array(url.path.utf8)+[UInt8(0)]
        guard bytes.count<=MemoryLayout.size(ofValue:a.sun_path) else{throw LinkError.refused}
        a.sun_len=UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of:&a.sun_path){$0.copyBytes(from:bytes)}
        if listenMode {
            let dir=url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var info=stat()
            guard lstat(dir.path,&info)==0,info.st_uid==getuid(),(info.st_mode & S_IFMT)==S_IFDIR,info.st_mode & 0o022==0 else{throw LinkError.refused}
            if lstat(url.path,&info)==0 {
                guard info.st_uid==getuid(),(info.st_mode & S_IFMT)==S_IFSOCK,unlink(url.path)==0 else{throw LinkError.refused}
            }
        }
        let result=withUnsafePointer(to:&a){ptr in ptr.withMemoryRebound(to:sockaddr.self,capacity:1){addr in
            listenMode ? bind(fd,addr,socklen_t(addr.pointee.sa_len)):connect(fd,addr,socklen_t(addr.pointee.sa_len))
        }}
        guard result==0 else{throw LinkError.closed}
        if listenMode {guard listen(fd,5)==0 else{throw LinkError.closed}}
        else {try verify(fd)}
        return h
    }
    static func start(_ url:URL=file,handler:@escaping(FileHandle)->Void)throws{
        let server=try link(url,listenMode:true)
        DispatchQueue.global(qos:.userInitiated).async {
            while true {
                let client=accept(server.fileDescriptor,nil,nil)
                if client<0 {if errno==EINTR{continue};return}
                _=fcntl(client,F_SETFD,FD_CLOEXEC)
                let h=FileHandle(fileDescriptor:client,closeOnDealloc:true)
                do {try verify(client)}catch{try? h.close();continue}
                DispatchQueue.global(qos:.userInitiated).async {handler(h);try? h.close()}
            }
        }
    }
}

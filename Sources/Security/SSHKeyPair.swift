import Foundation
import CryptoKit

enum SSHImportError:String,Error {
    case file="请选择一个可读的本机普通私钥文件，不支持链接或超过 128 KB 的文件。"
    case format="请选择 OpenSSH 私钥或无口令的 PKCS#1 RSA PEM 私钥，不要选择 .pub 文件。"
    case mismatch="同名 .pub 文件与私钥内的公钥不符，或公钥格式无效。原条目未更改。"
    case invalid="OpenSSH 无法验证该私钥，请检查格式和文件权限。"
}

struct SSHKeyPair {
    let secret:String,publicKey:String
    // System CryptoKit owns key generation. Only the OpenSSH container is
    // encoded here. https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.key
    // No helper process, temporary private file or exported passphrase.
    static func generate()throws->Self{
        let key=Curve25519.Signing.PrivateKey()
        let pub=key.publicKey.rawRepresentation
        func word(_ value:UInt32)->Data{withUnsafeBytes(of:value.bigEndian){Data($0)}}
        func field(_ data:Data)->Data{word(UInt32(data.count))+data}
        let algorithm=field(Data("ssh-ed25519".utf8))
        let publicBlob=algorithm+field(pub)
        let check=word(UInt32.random(in:UInt32.min...UInt32.max))
        var body=check+check+publicBlob
        body.append(field(key.rawRepresentation+pub))
        body.append(field(Data()))
        var next:UInt8=1
        while !body.count.isMultiple(of:8){body.append(next);next+=1}
        let none=field(Data("none".utf8))
        var wire=Data("openssh-key-v1\0".utf8)+none+none
        wire.append(field(Data()))
        wire.append(word(1))
        wire.append(field(publicBlob))
        wire.append(field(body))
        let text=wire.base64EncodedString(options:[.lineLength64Characters,.endLineWithLineFeed])
        let secret="-----BEGIN OPENSSH PRIVATE KEY-----\n"+text+"\n-----END OPENSSH PRIVATE KEY-----\n"
        guard let info=KeyInfo(secret),info.publicLine=="ssh-ed25519 "+publicBlob.base64EncodedString() else{throw SSHImportError.invalid}
        return Self(secret:secret,publicKey:info.publicLine)
    }
    private static func read(_ url:URL,optional:Bool=false)throws->String?{
        guard url.isFileURL else{throw SSHImportError.file}
        let fd=open(url.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        if fd<0 && optional && errno==ENOENT{return nil}
        guard fd>=0 else{throw SSHImportError.file}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        var s=stat()
        guard fstat(fd,&s)==0,s.st_mode & S_IFMT==S_IFREG,s.st_size>0,s.st_size<131072,
              let data=try handle.read(upToCount:131072),data.count==s.st_size,
              let text=String(data:data,encoding:.utf8) else{throw SSHImportError.file}
        return text
    }
    static func load(_ url:URL)throws->Self{
        guard url.pathExtension.lowercased() != "pub",let secret=try read(url),
              let info=KeyInfo(secret) else{throw SSHImportError.format}
        var publicKey=info.publicLine
        if let other=try read(url.appendingPathExtension("pub"),optional:true){
            guard let line=info.matchingLine(other) else{throw SSHImportError.mismatch}
            publicKey=line
        }
        return Self(secret:secret,publicKey:publicKey)
    }
}

extension KeyInfo {
    func matchingLine(_ line:String)->String?{
        let trimmed=line.trimmingCharacters(in:.whitespacesAndNewlines)
        let fields=trimmed.split(maxSplits:2,whereSeparator:{$0==" " || $0=="\t"})
        guard fields.count>=2,fields.prefix(2).joined(separator:" ")==publicLine else{return nil}
        if fields.count==2{return publicLine}
        let comment=String(fields[2])
        guard comment.utf8.count<=1024,Caller.safe(comment)==comment,!comment.uppercased().contains("{REF:") else{return nil}
        return publicLine+" "+comment
    }
}

extension Row {
    /// Legacy rows derive their public half on demand. A conflicting stored
    /// public half must never be displayed or used as a matching identity.
    var sshInfo:KeyInfo?{
        guard kind=="SSH 密钥",let info=KeyInfo(secret),
              sshPublicKey.map({info.matchingLine($0) != nil}) ?? true else{return nil}
        return info
    }
    var publicIdentity:String?{
        guard let info=sshInfo else{return nil}
        return sshPublicKey.flatMap{info.matchingLine($0)} ?? info.publicLine
    }
}

extension Library {
    func usingSSHKey(_ id:String)->[Row]{
        guard !id.isEmpty else{return []}
        return rows.filter{!$0.bin && $0.isServer && $0.server?.keyID==id}
    }
}

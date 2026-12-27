import Foundation
import Security

/// PKCS#1 PEM without a passphrase. Security.framework imports the original
/// key in memory. Only the exported *public* representation is reformatted.
enum RSAPublic {
    static func blob(_ lines:[Substring])->Data? {
        guard lines.count>2,lines.first=="-----BEGIN RSA PRIVATE KEY-----",lines.last=="-----END RSA PRIVATE KEY-----",
              let raw=Data(base64Encoded:lines.dropFirst().dropLast().joined()) else{return nil}
        let attrs=[kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPrivate] as CFDictionary
        guard let key=SecKeyCreateWithData(raw as CFData,attrs,nil),
              let publicKey=SecKeyCopyPublicKey(key),
              let encoded=SecKeyCopyExternalRepresentation(publicKey,nil) as Data? else{return nil}
        var bytes=encoded[...]
        func length(_ tag:UInt8)->Int? {
            guard bytes.popFirst()==tag,let b=bytes.popFirst() else{return nil}
            if b<128{return Int(b)}
            let count=Int(b & 127)
            guard (1...4).contains(count),count<=bytes.count else{return nil}
            let size=bytes.prefix(count).reduce(0){$0*256+Int($1)}
            bytes=bytes.dropFirst(count)
            return size
        }
        func integer()->Data?{
            guard let n=length(2),n>0,n<=bytes.count,bytes.first!<128 else{return nil}
            defer{bytes=bytes.dropFirst(n)}
            return Data(bytes.prefix(n))
        }
        guard let total=length(48),total==bytes.count,let modulus=integer(),let exponent=integer(),bytes.isEmpty else{return nil}
        // The two public integers occur in the opposite order in SSH (RFC 4253 §6.6).
        func field(_ payload:Data)->Data{withUnsafeBytes(of:UInt32(payload.count).bigEndian){Data($0)}+payload}
        return field(Data("ssh-rsa".utf8))+field(exponent)+field(modulus)
    }
}

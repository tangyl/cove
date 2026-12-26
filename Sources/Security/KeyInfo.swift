import AppKit
import CryptoKit

struct KeyInfo {
    let publicLine:String,fingerprint:String
    init?(_ text:String){
        let lines = text.split(whereSeparator:{$0.isNewline})
        guard lines.count > 2,lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----",lines.last == "-----END OPENSSH PRIVATE KEY-----",
              text.utf8.count < 131072,let d = Data(base64Encoded:lines.dropFirst().dropLast().joined()),d.starts(with:Data("openssh-key-v1\0".utf8)) else {return nil}
        var offset = 15
        func word()->Int? {
            guard offset+4 <= d.count else {return nil}
            defer {offset += 4}
            return d[offset..<offset+4].reduce(0){$0 * 256 + Int($1)}
        }
        func block()->Data? {
            guard let n = word(),n <= d.count-offset else {return nil}
            defer {offset += n}
            return d.subdata(in:offset..<offset+n)
        }
        guard block() != nil,block() != nil,block() != nil,word() == 1,let pub = block(),let body = block(),!body.isEmpty,offset == d.count,pub.count > 4 else {return nil}
        let n = pub.prefix(4).reduce(0){$0*256+Int($1)}
        guard n > 0,n < pub.count-4,let type = String(data:pub.subdata(in:4..<(4+n)),encoding:.ascii),
              ["ssh-ed25519","ssh-rsa","ecdsa-sha2-nistp256","ecdsa-sha2-nistp384","ecdsa-sha2-nistp521"].contains(type) else {return nil}
        publicLine = type+" "+pub.base64EncodedString()
        fingerprint = "SHA256:"+Data(SHA256.hash(data:pub)).base64EncodedString().replacingOccurrences(of:"=",with:"")
    }
}

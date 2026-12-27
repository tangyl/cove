import AppKit
import CryptoKit

struct KeyInfo {
    let publicLine:String,fingerprint:String,algorithm:String,encrypted:Bool
    init?(_ text:String){
        let lines = text.split(whereSeparator:{$0.isNewline})
        if lines.first=="-----BEGIN RSA PRIVATE KEY-----" {
            guard text.utf8.count<131072,let pub=RSAPublic.blob(lines) else{return nil}
            algorithm="ssh-rsa";encrypted=false
            publicLine=algorithm+" "+pub.base64EncodedString()
            fingerprint="SHA256:"+Data(SHA256.hash(data:pub)).base64EncodedString().replacingOccurrences(of:"=",with:"")
            return
        }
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
        guard let cipher=block(),let kdf=block(),let options=block(),word() == 1,let pub = block(),let body = block(),!body.isEmpty,offset == d.count,pub.count > 4 else {return nil}
        let n = pub.prefix(4).reduce(0){$0*256+Int($1)}
        guard n > 0,n < pub.count-4,let type = String(data:pub.subdata(in:4..<(4+n)),encoding:.ascii),
              ["ssh-ed25519","ssh-rsa","ecdsa-sha2-nistp256","ecdsa-sha2-nistp384","ecdsa-sha2-nistp521"].contains(type) else {return nil}
        encrypted=cipher != Data("none".utf8)
        algorithm=type
        if encrypted{
            guard !cipher.isEmpty,kdf==Data("bcrypt".utf8),!options.isEmpty,body.count>=16 else{return nil}
        }else{
            guard kdf==Data("none".utf8),options.isEmpty,body.count>=12,body.count%8==0,
                  body.prefix(4)==body.dropFirst(4).prefix(4),
                  body.dropFirst(8).starts(with:pub.prefix(4+n)) else{return nil}
        }
        if type=="ssh-ed25519"{
            let encoded=pub.dropFirst(4+n)
            guard encoded.count==36,encoded.prefix(4).elementsEqual([0,0,0,32]) else{return nil}
            if !encrypted{
                let part=body.dropFirst(8)
                guard part.starts(with:pub) else{return nil}
                let raw=part.dropFirst(pub.count)
                guard raw.count>=72,raw.prefix(4).elementsEqual([0,0,0,64]),
                      let key=try? Curve25519.Signing.PrivateKey(rawRepresentation:raw.dropFirst(4).prefix(32)),
                      key.publicKey.rawRepresentation==encoded.suffix(32),
                      raw.dropFirst(36).prefix(32)==encoded.suffix(32) else{return nil}
                let commentSize=raw.dropFirst(68).prefix(4).reduce(0){$0*256+Int($1)}
                guard commentSize<=raw.count-72 else{return nil}
                let padding=raw.dropFirst(72+commentSize)
                guard padding.count<=8,padding.enumerated().allSatisfy({$0.offset+1==Int($0.element)}) else{return nil}
            }
        }
        publicLine = type+" "+pub.base64EncodedString()
        fingerprint = "SHA256:"+Data(SHA256.hash(data:pub)).base64EncodedString().replacingOccurrences(of:"=",with:"")
    }
}

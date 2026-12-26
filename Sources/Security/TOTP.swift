import CryptoKit
import Foundation
struct TOTP {
    let key:SymmetricKey
    var algorithm = "SHA1", digits = 6, period = 30
    init?(_ input:String){
        var text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if text.lowercased().hasPrefix("otpauth:"){
            guard let u = URLComponents(string:text),u.host?.lowercased() == "totp",let params = u.queryItems else {return nil}
            func val(_ name:String)->String? {params.first{$0.name.lowercased() == name}?.value}
            guard let secret = val("secret") else {return nil}
            text = secret
            algorithm = (val("algorithm") ?? "SHA1").uppercased()
            digits = Int(val("digits") ?? "6") ?? 0;period = Int(val("period") ?? "30") ?? 0
        }
        guard ["SHA1","SHA256","SHA512"].contains(algorithm),[6,8].contains(digits),(1...300).contains(period),text.utf8.count <= 2048,text.utf8.allSatisfy({$0 < 128}) else {return nil}
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
        var data = Data(),bits = 0,buf = 0,padding = false
        for c in text.uppercased().utf8 {
            if c == 32 || c == 45 {continue}
            if c == 61 {padding = true;continue}
            guard !padding,let value = alphabet.firstIndex(of:c) else {return nil}
            buf = (buf<<5)|value;bits += 5
            if bits >= 8 {bits -= 8;data.append(UInt8(buf>>bits));buf &= (1<<bits)-1}
        }
        guard data.count >= 10,bits < 5,buf == 0 else {return nil}
        key = SymmetricKey(data:data)
    }
    func code(_ date:Date)->String{
        var counter = UInt64(max(0,date.timeIntervalSince1970)/Double(period)).bigEndian
        let bytes = withUnsafeBytes(of:&counter){Data($0)}
        let digest:[UInt8]
        switch algorithm {
        case "SHA256":digest = Array(HMAC<SHA256>.authenticationCode(for:bytes,using:key))
        case "SHA512":digest = Array(HMAC<SHA512>.authenticationCode(for:bytes,using:key))
        default:digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for:bytes,using:key))
        }
        let offset = Int(digest.last! & 15)
        let value = digest[offset..<(offset+4)].reduce(0){($0<<8)|Int($1)} & 0x7fffffff
        return String(format:"%0*d",digits,value % (digits == 6 ? 1000000:100000000))
    }
}

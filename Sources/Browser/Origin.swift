import Foundation
let allowedExtension = "chrome-extension://ejfembelbfjifkeojgenljjlebmfemhh/"
func httpsOrigin(_ address:String)->String? {
    guard !address.contains("\\"),let c = URLComponents(string:address),c.scheme?.lowercased() == "https",c.user == nil,c.password == nil,
          let host = c.url?.host?.lowercased(),!host.isEmpty,host.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0))}) else {return nil}
    var origin = "https://"+host
    if let port = c.port,port != 443 {guard (1...65535).contains(port) else {return nil};origin += ":\(port)"}
    return origin
}

// Separate from KP2A_URL. Only Cove interprets these as subdomain grants.
struct LoginDomains:Codable,Equatable {
    var include=[String]()
    var exclude=[String]()
    static func lines(_ text:String)->[String]{
        text.split(whereSeparator:{$0.isNewline}).map{$0.trimmingCharacters(in:.whitespaces).lowercased()}.filter{!$0.isEmpty}
    }
    static func validHost(_ host:String)->Bool{
        guard host.utf8.count<=253,host.utf8.allSatisfy({$0<128}) else{return false}
        let labels=host.split(separator:".",omittingEmptySubsequences:false)
        return labels.count>=2 && labels.last!.contains(where:{$0.isLetter}) && labels.allSatisfy{part in
            (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
            part.allSatisfy{$0.isLowercase || $0.isNumber || $0=="-"}
        }
    }
    static func validPattern(_ pattern:String)->Bool{
        guard pattern.hasPrefix("*.") else{return false}
        let base=String(pattern.dropFirst(2)),rules=DomainRules.shared
        guard validHost(base),!rules.exact.isEmpty else{return false}
        let domain=rules.domain(base)
        return !domain.isEmpty && domain==rules.domain("cove-check."+base)
    }
    var valid:Bool{
        !include.isEmpty && include.allSatisfy(Self.validPattern) &&
        exclude.allSatisfy{Self.validHost($0) || Self.validPattern($0)} &&
        Set(include).count==include.count && Set(exclude).count==exclude.count
    }
    static func covers(_ host:String,_ pattern:String)->Bool{
        pattern.hasPrefix("*.") ? host.hasSuffix(String(pattern.dropFirst())):host==pattern
    }
    func blocked(_ host:String)->Bool{exclude.contains{Self.covers(host,$0)}}
    func match(_ host:String)->String?{
        guard Self.validHost(host),valid,!blocked(host) else{return nil}
        return include.filter{Self.covers(host,$0)}.max{$0.count<$1.count}
    }
}

import AppKit

enum BrowserPolicy {
    static func searchOrigin(_ token:String)->String? {
        guard token.contains("."),!token.contains("@"),!token.contains("*") else{return nil}
        let url=token.contains("://") ? token:"https://"+token
        guard let origin=httpsOrigin(url),let host=URL(string:origin)?.host,host.contains(".") else{return nil}
        return origin
    }
    static func exact(_ r:Row,_ origin:String)->Bool{
        ([r.url]+r.links).contains{httpsOrigin($0)==origin}
    }
    static func matches(_ r:Row,_ origin:String,prepare:Bool=false)->Bool {
        guard r.kind=="登录",!r.bin,!r.expired,httpsOrigin(origin)==origin else{return false}
        let host=String(origin.dropFirst(8))
        if let rules=r.loginDomains,rules.blocked(String(host.prefix{$0 != ":"})){return false}
        if exact(r,origin){return true}
        return !prepare && r.loginDomains?.match(host) != nil
    }
    static func source(_ row:Row,_ all:[Row])->Row? {
        var item=row,seen=Set<String>()
        while item.kind=="登录" && !item.bin && !item.expired && seen.insert(item.id).inserted {
            if item.ref.isEmpty {return item.secret.uppercased().contains("{REF:") ? nil:item}
            guard let next=all.first(where:{$0.id==item.ref}) else{return nil}
            item=next
        }
        return nil
    }
    static func account(_ row:Row,_ all:[Row])->String?{
        account(row,lookup:{id in all.first{$0.id==id && !$0.bin}})
    }
    static func account(_ row:Row,lookup:(String)->Row?)->String?{
        if !row.user.uppercased().contains("{REF:"){return row.user}
        let value=row.user.lowercased()
        guard value.hasPrefix("{ref:u@i:"),value.hasSuffix("}"),let other=lookup(String(value.dropFirst(9).dropLast())),!other.bin,other.kind=="登录",!other.expired,!other.user.uppercased().contains("{REF:") else{return nil}
        return other.user
    }
}

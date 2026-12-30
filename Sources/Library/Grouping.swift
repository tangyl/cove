import Foundation
import Darwin

// The bundled public suffix list includes private hosting suffixes, wildcard
// rules, and exceptions. No request is sent to any domain in the vault.
struct DomainRules {
    static let shared=DomainRules(url:Bundle.main.url(forResource:"public_suffix_list",withExtension:"dat"))
    var exact=Set<String>(),wild=Set<String>(),exceptions=Set<String>()
    init(url:URL?){
        guard let url,let text=try? String(contentsOf:url,encoding:.utf8) else{return}
        for line in text.split(whereSeparator:{$0.isNewline}) where !line.hasPrefix("//"){
            let raw=String(line),name=String(raw.dropFirst(raw.hasPrefix("*.") ? 2:raw.hasPrefix("!") ? 1:0))
            let host=name.utf8.allSatisfy{$0<128} ? name:(URL(string:"https://"+name)?.host ?? name)
            if raw.hasPrefix("!") {exceptions.insert(host)}
            else if raw.hasPrefix("*."){wild.insert(host)}
            else{exact.insert(host)}
        }
    }
    func domain(_ address:String)->String{
        let input=address.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !input.isEmpty,let raw=URL(string:input.contains("://") ? input:"https://"+input)?.host?.lowercased() else{return ""}
        let h=raw.trimmingCharacters(in:CharacterSet(charactersIn:"."))
        var ip=in_addr()
        if h.contains(":") || inet_pton(AF_INET,h,&ip)==1 || exact.isEmpty{return h}
        let parts=h.split(separator:".")
        guard parts.count>1 else{return h}
        var suffix=1
        for offset in parts.indices {
            let rule=parts[offset...].joined(separator:".")
            let size=parts.count-offset
            if exceptions.contains(rule){suffix=size-1;break}
            if exact.contains(rule){suffix=max(suffix,size)}
            if offset>0 && wild.contains(rule){suffix=max(suffix,size+1)}
        }
        return parts.suffix(suffix+1).joined(separator:".")
    }
}
extension ServerInfo {
    var machine:String{
        var key=address.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        if key.hasSuffix("."){key.removeLast()}
        var ip=in6_addr()
        if inet_pton(AF_INET6,key,&ip)==1{
            var buf=[CChar](repeating:0,count:Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6,&ip,&buf,socklen_t(buf.count)) != nil{return String(cString:buf)}
        }
        return key.isEmpty ? "无地址":key
    }
}
struct Bucket:Identifiable {
    let id:String
    let rows:[Row]
}
// A snapshot belongs to one Library and never goes to disk. Row/group writes
// (including optimistic edits, rollback, refresh and lock) replace it entirely.
final class ListCache {
    var index:LookupIndex?
    var hits:Set<Int>?
    var hitQuery=""
    var summary:ListSummary?
    var groupNames:[String:String]?
    var activeOffsets:[String:Int]?
    var machines:[String:[Row]]?
    var documents=[Int:String]()
    var filtered:[Row]?
    var buckets:[Bucket]?
    var visible:[Row]?
    var offsets:[String:Int]?

    func resetFilter(){filtered=nil;resetGroups()}
    func resetGroups(){buckets=nil;resetVisibility()}
    func resetVisibility(){visible=nil;offsets=nil}
}

struct ListSummary {
    var total=0,stars=0,linked=0,trash=0,isolated=0,due=0
    var kinds=[String:Int](),folders=[String:Int]()
    var tags=[String]()
    var nextChange=Int.max
    let timestamp=Int(Date().timeIntervalSince1970)

    init(_ rows:[Row],activity:LocalActivity){
        var names=Set<String>()
        for row in rows{
            if row.isolated==true{isolated+=1}
            if row.bin{trash+=1;continue}
            total+=1
            if row.star{stars+=1}
            if row.linked{linked+=1}
            kinds[row.kind,default:0]+=1
            folders[row.group,default:0]+=1
            names.formUnion(row.tags)
            if row.kind=="API Key" || row.isKube{
                if activity.warning(row) != nil{due+=1}
                if let inactive=activity.inactiveDate(row){
                    let next=Int(ceil(inactive.timeIntervalSince1970))
                    if next>timestamp{nextChange=min(nextChange,next)}
                }
                // Wake the reminder UI only when a label can change.
                for date in [row.credential?.expires,row.credential?.rotate,row.kube?.starts,row.kube?.expires].compactMap({$0}) where date>timestamp {
                    for offset in [604800,86400,0] where date-offset>timestamp{
                        nextChange=min(nextChange,date-offset)
                    }
                }
            }
        }
        names.remove("Favorite")
        tags=names.sorted()
    }
}

extension Library {
    var summary:ListSummary{
        if let existing=listCache.summary{return existing}
        let fresh=ListSummary(rows,activity:activity)
        listCache.summary=fresh
        return fresh
    }
    func refreshReminders(now:Int=Int(Date().timeIntervalSince1970)){
        guard let cached=listCache.summary,now>=cached.nextChange || now<cached.timestamp else{return}
        listCache.summary=nil
        if scope=="due"{listCache.resetFilter()}
        objectWillChange.send()
    }
    var groupNames:[String:String]{
        if let existing=listCache.groupNames{return existing}
        let names=Dictionary(groups.map{($0.id,$0.name)},uniquingKeysWith:{first,_ in first})
        listCache.groupNames=names
        return names
    }
    func activeRow(_ id:String)->Row?{
        if listCache.activeOffsets==nil{
            var indices=[String:Int]()
            for i in rows.indices.reversed() where !rows[i].bin{indices[rows[i].id]=i}
            listCache.activeOffsets=indices
        }
        guard let index=listCache.activeOffsets?[id] else{return nil}
        return rows[index]
    }
    func serverAccounts(_ machine:String)->[Row]{
        if listCache.machines==nil{
            let live=rows.filter{!$0.bin && $0.server != nil}
            listCache.machines=Dictionary(grouping:live){$0.server?.machine ?? "无地址"}
        }
        return listCache.machines?[machine] ?? []
    }
    var grouped:Bool{scope=="domain" || scope=="account" || scope=="server"}
    var buckets:[Bucket]{
        if let cached=listCache.buckets{return cached}
        let result=makeBuckets()
        listCache.buckets=result
        return result
    }
    private func makeBuckets()->[Bucket]{
        let rows=filtered
        guard grouped else{return [Bucket(id:"",rows:rows)]}
        let byAccount=scope=="account"
        let map=Dictionary(grouping:rows){r -> String in
            if scope=="server"{return byMachine ? (r.server?.machine ?? "无地址"):(r.server?.environment ?? "其他")}
            if byAccount{return (BrowserPolicy.account(r,lookup:activeRow) ?? "").trimmingCharacters(in:.whitespacesAndNewlines)}
            return DomainRules.shared.domain(r.url.isEmpty ? r.links.first ?? r.loginDomains?.include.first.map{String($0.dropFirst(2))} ?? "":r.url)
        }
        return map.map{Bucket(id:$0.key,rows:$0.value)}.sorted{a,b in
            let left=bucketOrder[a.id] ?? Int.max,right=bucketOrder[b.id] ?? Int.max
            if left != right{return left<right}
            if a.id.isEmpty || b.id.isEmpty{return !a.id.isEmpty}
            if a.rows.count != b.rows.count{return a.rows.count>b.rows.count}
            let order=a.id.localizedStandardCompare(b.id)
            return order == .orderedSame ? a.id<b.id:order == .orderedAscending
        }
    }
    var visible:[Row]{
        if !grouped{return filtered}
        if let cached=listCache.visible{return cached}
        let result=buckets.filter{!collapsed.contains($0.id)}.flatMap{$0.rows}
        listCache.visible=result
        return result
    }
    func position(_ id:String)->Int?{
        guard !id.isEmpty else{return nil}
        if listCache.offsets==nil{
            var indices=[String:Int]()
            let items=visible
            indices.reserveCapacity(items.count)
            for i in items.indices.reversed(){indices[items[i].id]=i}
            listCache.offsets=indices
        }
        return listCache.offsets?[id]
    }
}

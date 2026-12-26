import SwiftUI

// Immutable index for background searches. A query can only publish into the
// Library generation that started it. No secret fields participate in matching.
struct LookupIndex{
    struct Document{
        let text:String
        let origins:Set<String>
        let domains:LoginDomains?
        let login:Bool
    }
    let docs:[Document]
    init?(_ rows:[Row],_ groups:[Folder]){
        let folders=Dictionary(groups.map{($0.id,$0.name)},uniquingKeysWith:{first,_ in first})
        var accounts=[String:String]()
        for row in rows where !row.bin{accounts[row.id]=row.user}
        var built=[Document]();built.reserveCapacity(rows.count)
        for row in rows{
            if Task.isCancelled{return nil}
            var ref=""
            if row.user.uppercased().hasPrefix("{REF:U@I:"),row.user.hasSuffix("}"){
                ref=accounts[String(row.user.dropFirst(9).dropLast()).lowercased()] ?? ""
            }
            let login=row.kind=="登录"
            let text=[row.search,row.tool?.alias ?? "",ref,folders[row.group] ?? ""].joined(separator:" ")
            let origins=login && !row.bin && !row.expired ? Set(([row.url]+row.links).compactMap(httpsOrigin)):[]
            built.append(Document(text:text,origins:origins,domains:login ? row.loginDomains:nil,login:login && !row.bin && !row.expired))
        }
        docs=built
    }
    func indices(_ query:String,limit:Int?=nil,restrict:Set<Int>?=nil)->[Int]{
        let tokens=query.split(whereSeparator:{$0.isWhitespace}).map{part in
            let s=String(part),origin=BrowserPolicy.searchOrigin(String(part))
            return (s,origin,origin.flatMap{URL(string:$0)?.host})
        }
        var result=[Int]()
        for (i,doc) in docs.enumerated(){
            if Task.isCancelled{return []}
            if let restrict,!restrict.contains(i){continue}
            if tokens.allSatisfy({term,origin,host in
                if let origin,let host{
                    if doc.domains?.blocked(host)==true{return false}
                    if doc.login && (doc.origins.contains(origin) || doc.domains?.match(String(origin.dropFirst(8))) != nil){return true}
                }
                return doc.text.localizedCaseInsensitiveContains(term)
            }){
                result.append(i)
                if result.count==limit{break}
            }
        }
        return result
    }
}
extension Library{
    func cancelLookup(){
        lookupTask?.cancel();lookupTask=nil
        if lookingUp{lookingUp=false}
    }
    func typeQuery(_ text:String){
        guard text != query else{return}
        let previous=query,indices=listCache.hits
        query=text
        // At 2,000 rows the cached filter takes a few ms. Publishing a transient
        // empty selection and rebuilding the detail view costs more than that.
        guard rows.count>=3_000,!text.isEmpty else{return}
        let cache=listCache
        let snapshot=rows,folders=groups,existing=cache.index
        // Adding a separate token can only narrow the preceding result.
        let narrow=text.hasPrefix(previous+" ") && !previous.isEmpty && cache.hitQuery==previous ? indices:nil
        lookingUp=true
        lookupTask=Task{
            let work=Task.detached(priority:.userInitiated){()->(LookupIndex,[Int])? in
                guard let index=existing ?? LookupIndex(snapshot,folders) else{return nil}
                return (index,index.indices(text,restrict:narrow))
            }
            let outcome=await withTaskCancellationHandler(operation:{await work.value},onCancel:{work.cancel()})
            guard !Task.isCancelled,listCache===cache,opened,query==text,let (index,hits)=outcome else{return}
            cache.index=index;cache.hits=Set(hits);cache.hitQuery=text
            cache.resetFilter()
            var results=hits.map{snapshot[$0]}.filter(matches)
            if scope=="recent"{results.sort{(activity.recent.firstIndex(of:$0.id) ?? 20)<(activity.recent.firstIndex(of:$1.id) ?? 20)}}
            cache.filtered=results
            lookupTask=nil;lookingUp=false
        }
    }
}

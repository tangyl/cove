import SwiftUI

extension Library {
    var title:String {
        switch scope{
        case "all":return "全部条目"
        case "domain":return "按主域名"
        case "account":return "按账号名"
        case "web":return "网站登录"
        case "server":return "服务器"
        case "files":return "文件包"
        case "notes":return "加密笔记"
        case "api":return "API Key 与云凭据"
        case "due":return "凭据提醒"
        case "kube":return "Kubernetes"
        case "ssh":return "SSH 密钥"
        case "star":return "个人收藏"
        case "recent":return "最近使用"
        case "link":return "关联账号"
        case "bin":return "回收站"
        default:return groups.first{$0.id==scope}?.name ?? String(scope.dropFirst())
        }
    }
    func matches(_ r:Row)->Bool {
        if r.bin {return scope=="bin"}
        switch scope {
        case "all":return true
        case "account","domain":return r.kind=="登录"
        case "web":return r.kind=="登录"
        case "server":return r.isServer
        case "files":return r.isFile
        case "notes":return r.isNote
        case "api":return r.kind=="API Key"
        case "due":return activity.warning(r) != nil
        case "kube":return r.isKube
        case "ssh":return r.kind=="SSH 密钥"
        case "star":return r.star
        case "recent":return activity.recent.contains(r.id)
        case "link":return r.linked
        case "bin":return false
        default: return scope.hasPrefix("#") ? r.tags.contains(String(scope.dropFirst())):r.group==scope
        }
    }
    var filtered:[Row] {
        if lookingUp{return []}
        if let result=listCache.filtered{return result}
        var result=filterRows()
        if scope=="recent"{result.sort{(activity.recent.firstIndex(of:$0.id) ?? 20)<(activity.recent.firstIndex(of:$1.id) ?? 20)}}
        listCache.filtered=result
        return result
    }
    private func filterRows()->[Row] {
        if let origin=locatedOrigin {return websiteRows(origin)}
        let tokens=query.split(whereSeparator:{$0.isWhitespace}).map{part in
            let value=String(part)
            let origin=BrowserPolicy.searchOrigin(value)
            return (value,origin,origin.flatMap{URL(string:$0)?.host})
        }
        if tokens.isEmpty{
            if scope=="all",summary.trash==0{return rows}
            return rows.filter(matches)
        }
        var result=[Row]()
        for (i,row) in rows.enumerated() where matches(row){
            let matchesAll=tokens.allSatisfy{term,origin,host in
                if let origin,row.kind=="登录" {
                    if let host,row.loginDomains?.blocked(host)==true{return false}
                    if BrowserPolicy.matches(row,origin){return true}
                }
                // Only the existing searchable fields. Never add passwords,
                // OTPs, key values, guarded notes or protected filenames.
                if listCache.documents[i]==nil{
                    let extra=[row.tool?.alias ?? "",account(row),groupNames[row.group] ?? ""]
                    listCache.documents[i]=row.search+" "+extra.joined(separator:" ")
                }
                return listCache.documents[i]?.localizedCaseInsensitiveContains(term)==true
            }
            if matchesAll{result.append(row)}
        }
        return result
    }
    var selected:Row? {
        if let index=position(chosen){return visible[index]}
        return visible.first
    }
    var tags:[String]{summary.tags}
    func account(_ r:Row)->String {
        if r.user.uppercased().hasPrefix("{REF:U@I:"),r.user.hasSuffix("}") {
            let target=r.user.dropFirst(9).dropLast().lowercased()
            if let source=activeRow(String(target)) {return source.user}
        }
        return r.user
    }
    func resolved(_ r:Row)->String? {
        var current=r,seen=Set<String>()
        while !current.ref.isEmpty {
            guard seen.insert(current.id).inserted,let next=activeRow(current.ref) else{return nil}
            current=next
        }
        guard !current.isKube else{return nil}
        return current.secret.uppercased().contains("{REF:") ? nil:current.secret
    }
}

extension Library {
    func resetList(){
        if !bucketOrder.isEmpty{bucketOrder=[:]}
        if !collapsed.isEmpty{collapsed=[]}
        if !chosen.isEmpty{chosen=""}
        clearMarks()
    }
    func clearMarks(){if !marked.isEmpty{marked=[]};rangeAnchor=nil}
    func filter(_ value:String){
        checkpoint()
        if selecting{selecting=false}
        if scope != value{scope=value}
        if !query.isEmpty{query=""}
        if locatedOrigin != nil{locatedOrigin=nil}
        resetList()
    }
    func pick(_ id:String,range:Bool=false,command:Bool=false){
        let previous=chosen
        if !selecting && !command && !range{
            if selected?.id != id{checkpoint()}
            if scope != "recent"{recordUse(id)}
        }
        chosen=id
        guard scope != "bin",selecting || command || range else{return}
        selecting=true
        if range {
            let ids=visible.map{$0.id}
            if let start=ids.firstIndex(of:rangeAnchor ?? previous),let end=ids.firstIndex(of:id){
                rangeAnchor=ids[start]
                marked.formUnion(ids[min(start,end)...max(start,end)])
                return
            }
        }
        rangeAnchor=id
        if !marked.insert(id).inserted {marked.remove(id)}
    }
    func toggleAll(){
        guard selecting,scope != "bin" else{return}
        let ids=Set(visible.map{$0.id})
        rangeAnchor=nil
        marked=marked==ids ? []:ids
    }
    func confirmTrash(_ ids:Set<String>){
        guard selecting,scope != "bin",!ids.isEmpty,ids==marked,
              ids.isSubset(of:Set(visible.map{$0.id})) else{return}
        moveToTrash(ids)
    }
    func move(_ n:Int){
        let all=visible
        guard !all.isEmpty else{return}
        let index=position(chosen) ?? 0
        chosen=all[min(max(0,index+n),all.count-1)].id
    }
}

extension Library {
    static func sortedRows(_ rows:[Row])->[Row]{
        rows.sorted{a,b in
            if (a.pinned==true) != (b.pinned==true){return a.pinned==true}
            if a.star != b.star{return a.star}
            for (left,right) in [(a.label,b.label),(a.user,b.user),(a.url,b.url)] {
                let order=left.localizedStandardCompare(right)
                if order != .orderedSame{return order == .orderedAscending}
            }
            return a.id<b.id
        }
    }
}

extension Library {
    func filterAllKeepingQuery(){
        selecting=false
        scope="all"
    }
    func newRow(){
        if scope=="kube"{Task{await reviewKubeImport()};return}
        if scope=="files"{importFiles();return}
        draft=Row(group:groups.first{$0.id==scope}?.id ?? groups.first?.id ?? "",tags:scope.hasPrefix("#") ? [String(scope.dropFirst())]:[],kind:scope=="notes" ? "安全笔记":scope=="server" ? "服务器":scope=="ssh" ? "SSH 密钥":(scope=="api" || scope=="due") ? "API Key":"登录")
    }
}

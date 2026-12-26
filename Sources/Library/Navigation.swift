import SwiftUI

struct NavigationPoint {
    let scope,query,chosen:String
    let origin:String?
    let offset:CGFloat
    let collapsed:Set<String>
    let order:[String:Int]
    let machine:Bool
}
extension Library {
    var rememberRecent:Bool{UserDefaults.standard.bool(forKey:"rememberRecent")}
    func recordUse(_ id:String,issued:Bool=false){
        guard opened,!id.isEmpty,let row=activeRow(id),!activityBlocked else{return}
        if !rememberRecent && !issued{return}
        var next=activity
        if rememberRecent{
            next.recent.removeAll{$0==id}
            next.recent.insert(id,at:0)
            next.recent=Array(next.recent.prefix(20))
        }
        if issued && row.kind=="API Key"{next.issued[id]=Date()}
        activity=next;storeActivity()
    }
    func eraseRecent(){
        activity.recent=[];storeActivity()
        if scope=="recent"{filter("all")}
    }
    func clearNavigation(){
        past=[];future=[];listOffset=0;restoreOffset=0
    }
    var point:NavigationPoint{
        NavigationPoint(scope:scope,query:query,chosen:selected?.id ?? chosen,origin:locatedOrigin,offset:listOffset,collapsed:collapsed,order:bucketOrder,machine:byMachine)
    }
    func checkpoint(){
        guard opened,!selecting else{return}
        let next=point
        if let last=past.last,last.scope==scope,last.query==query,last.chosen==next.chosen,last.collapsed==collapsed{return}
        past=Array((past+[next]).suffix(40));future=[]
    }
    func navigate(forward:Bool){
        guard canMerge,!managingBackups,!managingApprovals,!showWorkspace else{return}
        let now=point
        guard let next=forward ? future.popLast():past.popLast() else{return}
        if forward{past.append(now)}else{future.append(now)}
        if next.scope=="server"{byMachine=next.machine}
        scope=next.scope=="recent" && !rememberRecent ? "all":next.scope
        query=next.query;locatedOrigin=next.origin
        bucketOrder=next.order;collapsed=next.collapsed;chosen=next.chosen
        if position(chosen)==nil{chosen=visible.first?.id ?? ""}
        restoreOffset=next.offset
        scrollRevision+=1
    }
    func visit(_ id:String){
        guard activeRow(id) != nil else{return}
        filter("all");chosen=id;recordUse(id)
    }
}

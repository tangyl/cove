import SwiftUI

struct DuplicateKey:Hashable {
    let site,account:String
    init?(_ row:Row){
        guard !row.bin,row.kind=="登录",let origin=httpsOrigin(row.url),!row.user.isEmpty,
              !row.user.uppercased().contains("{REF:"),row.ref.isEmpty else{return nil}
        site=origin;account=row.user
    }
}
struct DuplicateSet:Identifiable{
    let id:DuplicateKey,rows:[Row]
    static func find(_ rows:[Row])->[Self]{
        var grouped=[DuplicateKey:[Row]]()
        for row in rows{if let key=DuplicateKey(row){grouped[key,default:[]].append(row)}}
        return grouped.filter{$0.value.count>1}.map{Self(id:$0.key,rows:$0.value)}.sorted{
            ($0.id.site,$0.id.account)<($1.id.site,$1.id.account)
        }
    }
}
enum BatchChoice:String,CaseIterable{case group="移动分组",tag="添加标签",star="加入收藏",unstar="取消收藏"}
extension Library{
    // Only mutate metadata. An export/import round trip would lose opaque fields
    // and invalidate the user's individual program and attachment bindings.
    func batchUpdate(_ operation:BatchChoice,ids:Set<String>,value:String=""){
        guard selecting,ids==marked,!ids.isEmpty,ids.isSubset(of:Set(visible.map{$0.id})) else{return}
        let label=value.trimmingCharacters(in:.whitespacesAndNewlines)
        if operation == .group && groupNames[value]==nil{problem="目标分组不存在。";return}
        if operation == .tag && (label.isEmpty || label.count>64 || label=="Favorite" || label.contains(where:{",，;；:\n\r".contains($0)})){
            problem="请输入一个有效标签，最多 64 个字符。";return
        }
        var edits=[Row]()
        for var row in rows where ids.contains(row.id){
            guard !row.bin,row.isolated != true else{problem="请取消选择隔离或已删除的条目。";return}
            switch operation{
            case .group:row.group=value
            case .tag:if !row.tags.contains(label){row.tags.append(label)}
            case .star,.unstar:
                row.star=operation == .star;row.tags.removeAll{$0=="Favorite"}
                if row.star{row.tags.append("Favorite")}
            }
            if row != activeRow(row.id){edits.append(row)}
        }
        if edits.isEmpty{message("所选条目已符合设置。");return}
        applyMetadata(edits,trash:[])
    }
    func duplicateIssue(_ keep:Row,_ other:Row)->String?{
        guard let key=DuplicateKey(keep),key==DuplicateKey(other),keep.id != other.id else{return "网址或账号不一致。"}
        guard !keep.expired,keep.secret.utf8.elementsEqual(other.secret.utf8),!keep.secret.isEmpty,keep.otp.utf8.elementsEqual(other.otp.utf8),
              !keep.secret.uppercased().contains("{REF:") else{return "密码、验证码或有效性有差异，请先核对原条目。"}
        guard keep.loginDomains==other.loginDomains,Set(keep.links)==Set(other.links),keep.url==other.url,
              keep.notes==other.notes,keep.guarded==other.guarded else{return "登录路径、关联规则或备注不同，请分别核对。"}
        guard !rows.contains(where:{!$0.bin && ($0.ref==other.id || $0.accountID==other.id || $0.user.lowercased()=="{ref:u@i:"+other.id+"}")}) else{return "另一条记录仍被引用。"}
        return nil
    }
    func combine(_ keep:Row,_ other:Row){
        guard canMerge,!stale,activeRow(keep.id)==keep,activeRow(other.id)==other else{problem="记录已变化，请重新预览。";return}
        if let issue=duplicateIssue(keep,other){problem=issue;return}
        var target=keep
        target.tags=Array(Set(keep.tags+other.tags)).sorted()
        target.star=keep.star || other.star
        if target.star && !target.tags.contains("Favorite"){target.tags.append("Favorite")}
        applyMetadata([target],trash:[other.id])
    }
    private func applyMetadata(_ changed:[Row],trash:Set<String>){
        guard opened,!busy,!stale,!quitWaiting,!edgeActive,draft==nil,!addingGroup,!mergeWriting,saveRun?.recovering != true,
              let file,let bytes,let worker=workerURL else{problem="请等待当前操作结束。";return}
        let run=saveRun ?? SaveRun(self,file:file,worker:worker,previous:bytes)
        var ops=[Mutation(op:"metadata",metadata:changed.map{MetadataChange(id:$0.id,group:$0.group,tags:$0.tags,star:$0.star)})]
        if !trash.isEmpty{ops.append(Mutation(op:"moves",moves:Dictionary(uniqueKeysWithValues:trash.map{($0,"")})))}
        guard stageChanges(run,run.queued+ops) else{return}
        let map=Dictionary(uniqueKeysWithValues:changed.map{($0.id,$0)})
        var result=rows
        for i in result.indices{
            if let entry=map[result[i].id]{result[i]=entry}
            if trash.contains(result[i].id){result[i].bin=true}
        }
        rows=Self.sortedRows(result);selecting=false;clearMarks();undoTargets=[:];problem=""
        startQueue(run)
        message(trash.isEmpty ? "已更新 \(changed.count) 项，正在后台保存":"已合并标签与收藏，另一条已移入回收站")
    }
}

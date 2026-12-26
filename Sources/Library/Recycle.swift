import AppKit

// Empty destination means trash. A group ID means restore to that group.
extension Library {
    func moveToTrash(_ ids:Set<String>){
        let items=rows.filter{ids.contains($0.id) && !$0.bin}
        guard !items.isEmpty,items.count==ids.count else{return}
        let destinations=Dictionary(uniqueKeysWithValues:items.map{($0.id,$0.group)})
        // Catch ordinary references before removing anything from the list.
        // The KDBX worker additionally checks references in custom fields.
        if rows.contains(where:{r in
            guard !r.bin,!ids.contains(r.id) else{return false}
            return ids.contains(r.server?.keyID ?? "") || ids.contains(r.ref) || (r.user.lowercased().hasPrefix("{ref:u@i:") && ids.contains(String(r.user.lowercased().dropFirst(9).dropLast())))
        }) {problem=Failure.referenced.rawValue;return}
        guard enqueueMoves(destinations.mapValues{_ in ""}) else{return}
        selecting=false;clearMarks()
        undoTargets=destinations
        let tag=UUID();undoTag=tag
        DispatchQueue.main.asyncAfter(deadline:.now()+7){[weak self] in
            if self?.undoTag==tag {self?.undoTargets=[:]}
        }
    }
    func undoTrash(){
        let restore=undoTargets.filter{key,_ in rows.contains{$0.id==key && $0.bin}}
        if enqueueMoves(restore){undoTargets=[:]}
    }
    func restoreRow(_ row:Row){
        guard row.bin else{return}
        let target=undoTargets[row.id] ?? originalFolders[row.id]
        if let target {
            if enqueueMoves([row.id:target]){undoTargets.removeValue(forKey:row.id)}
        }else {perform("restore",row:row)}
    }
    private func enqueueMoves(_ moves:[String:String])->Bool{
        guard opened,!busy,!quitWaiting,!moves.isEmpty,!stale,let file,let bytes,let worker=workerURL else{
            if stale {problem=Failure.conflict.rawValue}
            return false
        }
        guard !rows.contains(where:{$0.isolated==true && moves[$0.id] != nil}) else{problem="异常文件包已隔离，请先从备份恢复。";return false}
        guard saveRun?.recovering != true else{message("正在保留恢复副本，请稍后重试。");return false}
        guard !edgeActive else{message("请先结束 Edge 填充或保存操作。");return false}
        let current=visible
        // Preserve the order the user saw, even when bucket sizes change.
        if grouped {
            bucketOrder=Dictionary(uniqueKeysWithValues:buckets.enumerated().map{($0.element.id,$0.offset)})
        }
        let pos=current.firstIndex{$0.id==chosen} ?? 0
        let run=saveRun ?? SaveRun(self,file:file,worker:worker,previous:bytes)
        var next=rows
        for i in next.indices {
            let id=next[i].id
            guard let group=moves[id] else{continue}
            if group.isEmpty {originalFolders[id]=next[i].group}
            else {next[i].group=group}
            next[i].bin=group.isEmpty

        }
        var queue=run.queued
        if let last=queue.last?.moves,last.keys.sorted()==moves.keys.sorted(),
           last.allSatisfy({$0.value.isEmpty}),moves.allSatisfy({!$0.value.isEmpty}) {
            queue.removeLast()
        }else{queue.append(Mutation(op:"moves",moves:moves))}
        guard stageChanges(run,queue) else{return false}
        startQueue(run)
        rows=next;problem="";toast=""
        let remaining=visible
        let ids=Set(remaining.map{$0.id})
        let forward=current.dropFirst(pos).first{ids.contains($0.id)}
        let backward=current.prefix(pos).reversed().first{ids.contains($0.id)}
        chosen=forward?.id ?? backward?.id ?? remaining.first?.id ?? ""
        return true
    }
}

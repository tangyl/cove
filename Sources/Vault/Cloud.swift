import Foundation

struct CloudStatus {
    var versions=[CloudVersion]()
    var text:String
    var changed=false,conflict=false,available=true
    static func check(_ url:URL,_ stamp:Date?,_ manual:Bool)->CloudStatus{
        do{
            let v=try url.resourceValues(forKeys:[.isUbiquitousItemKey,.contentModificationDateKey,.ubiquitousItemIsUploadedKey,.ubiquitousItemIsUploadingKey,.ubiquitousItemUploadingErrorKey,.ubiquitousItemDownloadingErrorKey,.ubiquitousItemDownloadingStatusKey,.ubiquitousItemHasUnresolvedConflictsKey])
            if v.isUbiquitousItem==true {
                let versions=(NSFileVersion.unresolvedConflictVersionsOfItem(at:url) ?? []).compactMap(CloudVersion.init)
                if !versions.isEmpty || v.ubiquitousItemHasUnresolvedConflicts==true {
                    if v.ubiquitousItemDownloadingStatus == .notDownloaded {
                        try? FileManager.default.startDownloadingUbiquitousItem(at:url)
                        return CloudStatus(text:"正在获取冲突版本",conflict:true,available:false)
                    }
                    return CloudStatus(versions:versions,text:"iCloud 存在冲突",conflict:true,available:false)
                }
            }
            let changed=stamp != nil && v.contentModificationDate != stamp
            if v.isUbiquitousItem != true{return CloudStatus(text:"本机文件",changed:changed)}
            if v.ubiquitousItemDownloadingError != nil {return CloudStatus(text:"iCloud 下载异常",available:false)}
            if let state=v.ubiquitousItemDownloadingStatus,state != .current {
                try? FileManager.default.startDownloadingUbiquitousItem(at:url)
                return CloudStatus(text:"正在获取云端更新",available:false)
            }
            if v.ubiquitousItemUploadingError != nil{return CloudStatus(text:"iCloud 上传异常",changed:changed)}
            if v.ubiquitousItemIsUploading==true {return CloudStatus(text:"iCloud 上传中",changed:changed)}
            return CloudStatus(text:v.ubiquitousItemIsUploaded==true ? "已上传 iCloud":"等待 iCloud 上传",changed:changed)
        }catch{return CloudStatus(text:"文件暂时不可用",available:false)}
    }
}
extension Library {
    func refreshCloud(manual:Bool=false){
        guard opened,!busy,!savingChanges,let file else{return}
        if checking{if replica != nil && (manual || replicaPending){syncRetry=true};return}
        if let replica{refreshReplica(replica,manual:manual);return}
        let token=session,stamp=lastStamp,old=bytes
        checking=true
        Task {
            let state=await Task.detached(priority:.utility){CloudStatus.check(file,stamp,manual)}.value
            guard token==session else{return}
            defer{checking=false}
            guard opened,!busy,!savingChanges,bytes==old else{return}
            if cloud != state.text {cloud=state.text}
            if state.conflict {handleCloudConflict(state.versions);return}
            if state.available {seenVersions.removeAll();if hasCloudConflict{hasCloudConflict=false}}
            if !state.available {return}
            if manual || state.changed || stale {
                let current=await Task.detached{try? Store.read(file)}.value
                guard token==session,opened,!busy,!savingChanges,bytes==old else{return}
                guard let current else{stale=true;return}
                if old==current{
                    lastStamp=try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
                    if stale{stale=false}
                    if manual {message("已核对本机文件 · "+state.text)}
                    return
                }
                if !stale{stale=true}
                if !edgeActive,draft==nil,!addingGroup,!selecting,(!reloadFailed || manual){
                    perform("refresh")
                }
            }
        }
    }
}

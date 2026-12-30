import Foundation

/// An open from a replica only reads the private working files. A fresh
/// download is accepted as a baseline only after KDBX and disk verification.
struct VaultOpening {
    let result:Response,bytes:Data
    let replica:VaultReplica?
    let cached,pending:Bool
    let verifySeconds,readSeconds:Double
    static func open(_ req:Request,at file:URL,using runtime:VaultSession,fromCloud:Bool=false)throws->Self{
        let start=ProcessInfo.processInfo.systemUptime
        let candidate=VaultReplica.forFile(file)
        let snapshot=try candidate?.read()
        var input=req
        if let snapshot,!fromCloud {
            input.blob=snapshot.current
            let read=ProcessInfo.processInfo.systemUptime
            let result=try runtime.request(input)
            let verified=ProcessInfo.processInfo.systemUptime
            guard let live=try candidate?.read(),live.current==snapshot.current else{throw Failure.conflict}
            return Self(result:result,bytes:live.current,replica:candidate,cached:true,pending:live.pending != nil,
                        verifySeconds:verified-read,readSeconds:read-start+ProcessInfo.processInfo.systemUptime-verified)
        }
        guard snapshot?.pending==nil else{throw Failure.conflict}
        let data=try Store.read(file,allowConflict:true)
        input.blob=data
        let read=ProcessInfo.processInfo.systemUptime
        let result=try runtime.request(input)
        let verified=ProcessInfo.processInfo.systemUptime
        guard try Store.read(file,allowConflict:true)==data else{throw Failure.conflict}
        if let candidate{try candidate.seed(data,replacing:snapshot)}
        return Self(result:result,bytes:data,replica:candidate,cached:false,pending:false,
                    verifySeconds:verified-read,readSeconds:read-start+ProcessInfo.processInfo.systemUptime-verified)
    }
}

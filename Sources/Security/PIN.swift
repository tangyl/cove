import Foundation
import CryptoKit
import CommonCrypto
import LocalAuthentication

enum PINPolicy {
    // Never suggest a PIN in response to a failed scan, lockout or missing enrollment.
    static func eligible(_ type:LABiometryType,_ code:Int?)->Bool{
        type == .none && code==LAError.Code.biometryNotAvailable.rawValue
    }
    static func noSensor()->Bool{
        let context=LAContext()
        var error:NSError?
        _=context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:&error)
        return eligible(context.biometryType,error?.code)
    }
    static let attempts=5
    static func valid(_ pin:String)->Bool{
        let count=pin.utf8.count
        guard (6...12).contains(count),pin.utf8.allSatisfy({(48...57).contains($0)}) else{return false}
        if ["12345678901234567890","09876543210987654321"].contains(where:{$0.contains(pin)}){return false}
        let seq=Array(pin.utf8)
        for n in 1...3 where seq.indices.allSatisfy({seq[$0]==seq[$0%n]}){return false}
        return !["112233","123123","121314","5201314","654321","159753","147258","123321","111222"].contains(pin)
    }
}

enum PINIssue:Error {
    case unavailable,invalid,disabled,changed,master,confirm,storage,denied(Int)
    var message:String{
        switch self{
        case .unavailable:return "PIN 不可用。请用主密码解锁后在「设置 → 安全」检查。"
        case .invalid:return "请使用 6 至 12 位数字，避免连续、重复或常见组合。"
        case .disabled:return "PIN 已暂停。请用主密码重新解锁。"
        case .changed:return "密码库或验证状态已变化，请重试。"
        case .master:return "主密码不正确。"
        case .confirm:return "两次输入的 PIN 不一致。"
        case .storage:return "本机 PIN 凭据无法保存或读取。请使用主密码。"
        case .denied(let n):return "PIN 不正确，还可尝试 \(n) 次。"
        }
    }
}

/// The PIN is never a KDBX password or an IPC parameter. The authenticated
/// envelope is scoped to a vault and additionally protected by local storage.
struct PINRecord:Codable,Equatable {
    let salt:Data,box:Data
    // Absent on the original 4.10.0 no-reader records.
    let lidOnly:Bool?
    private static func derive(_ pin:String,_ salt:Data)throws->SymmetricKey{
        guard salt.count==32,(6...12).contains(pin.utf8.count),pin.utf8.allSatisfy({(48...57).contains($0)}) else{throw PINIssue.invalid}
        var output=[UInt8](repeating:0,count:32)
        defer{output.withUnsafeMutableBytes{if let p=$0.baseAddress{memset_s(p,$0.count,0,$0.count)}}}
        let result=pin.withCString{ptr in
            salt.withUnsafeBytes{raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),ptr,pin.utf8.count,
                    raw.bindMemory(to:UInt8.self).baseAddress,salt.count,CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    600_000,&output,32)
            }
        }
        guard result==kCCSuccess else{throw PINIssue.storage}
        return SymmetricKey(data:output)
    }
    private static func context(_ binding:Data,lidOnly:Bool)->Data{
        Data((lidOnly ? "Cove.LidPIN.v1":"Cove.LocalPIN.v1").utf8)+binding
    }
    static func seal(_ password:String,pin:String,binding:Data,lidOnly:Bool=false)throws->Self{
        guard !password.isEmpty,PINPolicy.valid(pin),!binding.isEmpty else{throw PINIssue.invalid}
        let salt=SymmetricKey(size:.bits256).withUnsafeBytes{Data($0)}
        let key=try derive(pin,salt)
        guard let box=try AES.GCM.seal(Data(password.utf8),using:key,authenticating:context(binding,lidOnly:lidOnly)).combined else{throw PINIssue.storage}
        return Self(salt:salt,box:box,lidOnly:lidOnly ? true:nil)
    }
    func open(_ pin:String,binding:Data)throws->String{
        let key=try Self.derive(pin,salt)
        let raw=try AES.GCM.open(AES.GCM.SealedBox(combined:box),using:key,authenticating:Self.context(binding,lidOnly:lidOnly==true))
        guard let password=String(data:raw,encoding:.utf8),!password.isEmpty else{throw PINIssue.storage}
        return password
    }
}

/// Only the PIN-encrypted envelope survives an ordinary lock. The local
/// workspace key is dropped and cannot be used before the first full open.
@MainActor final class PINSession {
    static let filename="quick-pin-v1.sealed"
    let record:PINRecord,binding:Data
    var remaining=PINPolicy.attempts
    var checking=false
    init(_ record:PINRecord,binding:Data){self.record=record;self.binding=binding}
}

extension Library {
    // A portable Mac can enroll before the lid is closed. A PIN
    // enrolled for closed-display use cannot become an unrestricted PIN.
    var recoveryWithMaster:Bool{noSensor || lid == .external}
    var requiresLid:Bool{pinSession?.record.lidOnly==true || !noSensor || touchEnabled}
    var supportsPIN:Bool{noSensor || lid != .unknown || pinSession != nil}
    var offersPIN:Bool{!requiresLid || (lid == .external && pinSession != nil)}
    var usingPIN:Bool{offersPIN && pinSession != nil && !pinBlocked}
    var touchUnlockReady:Bool{touchEnabled && !usingPIN && !pinBlocked}
    var quickUnlockReady:Bool{usingPIN || touchUnlockReady}
    var authName:String{offersPIN ? "PIN":"Touch ID"}
    var approvalIcon:String{offersPIN ? "number.square":"touchid"}
    var canManagePIN:Bool{
        supportsPIN && replicaReady && canMerge && !managingBackups && !managingApprovals && !stale &&
        !showWorkspace && !duplicatesOpen && !batchOpen && !hasCloudConflict &&
        !password.isEmpty && local != nil && file != nil && reviewPanel==nil
    }
    func loadPIN(_ store:LocalStore){
        pinSession=nil;pinBlocked=false
        guard supportsPIN,FileManager.default.fileExists(atPath:store.url(PINSession.filename).path) else{return}
        do{
            let entry=try store.read(PINSession.filename,as:PINRecord.self)
            guard entry.salt.count==32,entry.box.count>28 else{throw PINIssue.storage}
            pinSession=PINSession(entry,binding:store.binding)
        }catch{localWarning="无法读取本机 PIN 设置，请用主密码解锁并重新设置。"}
    }
    /// A local settings change needs the live vault's master password. An
    /// unattended open window must not offer unlimited guesses at it.
    func verifyPINMaster(_ master:String)throws{
        guard supportsPIN else{throw PINIssue.unavailable}
        try verifyOpenMaster(master)
    }
    func verifyOpenMaster(_ master:String)throws{
        guard opened,!password.isEmpty else{throw PINIssue.unavailable}
        guard !master.isEmpty,master.utf8.elementsEqual(password.utf8) else{
            masterChecksRemaining-=1
            if masterChecksRemaining==0{
                pinSession=nil
                lock()
                problem="请使用主密码重新解锁。"
            }
            throw PINIssue.master
        }
        masterChecksRemaining=PINPolicy.attempts
    }
    func configurePIN(master:String,newPIN:String?,repeatPIN:String)async throws{
        guard canManagePIN,let local else{throw PINIssue.unavailable}
        try verifyPINMaster(master)
        let token=session,name=PINSession.filename
        if let newPIN{
            guard newPIN==repeatPIN else{throw PINIssue.confirm}
            guard PINPolicy.valid(newPIN),newPIN != master else{throw PINIssue.invalid}
            let binding=local.binding,lidOnly=requiresLid
            let entry=try await Task.detached(priority:.userInitiated){
                let record=try PINRecord.seal(master,pin:newPIN,binding:binding,lidOnly:lidOnly)
                guard try record.open(newPIN,binding:binding).utf8.elementsEqual(master.utf8) else{throw PINIssue.storage}
                return record
            }.value
            guard canManagePIN,session==token,self.local?.binding==binding,!Task.isCancelled else{throw PINIssue.changed}
            do{
                try local.seal(entry,name)
                guard try local.read(name,as:PINRecord.self)==entry else{throw PINIssue.storage}
            }catch{pinSession=nil;throw PINIssue.storage}
            pinSession=PINSession(entry,binding:binding)
        }else{
            try FileManager.default.removeItem(at:local.url(name))
            pinSession=nil
        }
        pinBlocked=false
    }

    /// Main window, Edge and every review panel share the same attempt budget.
    /// Reserve a try before leaving the main actor, even if the caller disappears.
    func validatePIN(_ input:String)async throws->String{
        guard usingPIN,let gate=pinSession,!gate.checking,gate.remaining>0,!quitWaiting else{throw PINIssue.unavailable}
        let revision=authRevision
        guard currentAuth(revision) else{throw PINIssue.unavailable}
        let token=session,record=gate.record,binding=gate.binding
        gate.checking=true;gate.remaining-=1
        defer{gate.checking=false}
        let result=await Task.detached(priority:.userInitiated){try? record.open(input,binding:binding)}.value
        guard pinSession===gate else{throw PINIssue.changed}
        guard let result,!opened || result.utf8.elementsEqual(password.utf8) else{
            if gate.remaining==0{
                pinSession=nil;pinBlocked=true
                lock()
                problem=PINIssue.disabled.message
                throw PINIssue.disabled
            }
            throw PINIssue.denied(gate.remaining)
        }
        gate.remaining=PINPolicy.attempts
        guard token==session,usingPIN,currentAuth(revision),!Task.isCancelled,!quitWaiting else{throw PINIssue.changed}
        return result
    }
    func unlockPIN(_ pin:String){
        guard usingPIN,!opened,!creating,!edgeActive,!busy,!quitWaiting,!savingChanges,reviewPanel==nil else{return}
        let token=session,revision=authRevision
        busy=true;progress="正在验证 PIN…";problem=""
        Task{
            do{
                let pw=try await validatePIN(pin)
                guard session==token,!opened,!edgeActive else{return}
                busy=false
                perform("open",pw:pw,pinRevision:revision){[weak self] ok in
                    guard let self,!ok,self.session==token,self.problem==Failure.bad.rawValue else{return}
                    self.pinSession=nil
                    self.problem="此 PIN 无法打开当前密码库，请使用主密码。"
                }
            }catch{
                guard token==session else{return}
                busy=false;problem=(error as? PINIssue)?.message ?? PINIssue.unavailable.message
            }
        }
    }
}

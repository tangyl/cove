import Foundation
import CryptoKit
import LocalAuthentication

// Only an opaque device key handle and authenticated ciphertext leave memory.
struct TouchRecord:Codable {
    typealias DeviceKey=SecureEnclave.P256.KeyAgreement.PrivateKey
    let handle:Data,peer:Data,box:Data
    static func binding(_ file:URL)->Data {
        Data(SHA256.hash(data:Data(file.standardizedFileURL.path.utf8)))
    }
    static func key(_ shared:SharedSecret,_ file:URL)->SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:binding(file),
            sharedInfo:Data("local.tangyl.CoveTwo.touch.v1".utf8),outputByteCount:32)
    }
    static func seal(_ password:String,file:URL,handle:Data,recipient:P256.KeyAgreement.PublicKey)throws->Self {
        let ephemeral=P256.KeyAgreement.PrivateKey()
        let shared=try ephemeral.sharedSecretFromKeyAgreement(with:recipient)
        let sealed=try AES.GCM.seal(Data(password.utf8),using:key(shared,file))
        guard let box=sealed.combined else{throw Failure.verify}
        return Self(handle:handle,peer:ephemeral.publicKey.x963Representation,box:box)
    }
    static func create(_ password:String,file:URL)throws->Self {
        guard SecureEnclave.isAvailable,
              let acl=SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                    [.privateKeyUsage,.biometryCurrentSet],nil) else{throw Failure.verify}
        let device=try DeviceKey(accessControl:acl)
        return try seal(password,file:file,handle:device.dataRepresentation,recipient:device.publicKey)
    }
    func read(_ shared:SharedSecret,file:URL)throws->String {
        let plain=try AES.GCM.open(AES.GCM.SealedBox(combined:box),using:Self.key(shared,file))
        guard let value=String(data:plain,encoding:.utf8),!value.isEmpty else{throw Failure.verify}
        return value
    }
    func unlock(_ file:URL,context:LAContext)throws->String {
        let device=try DeviceKey(dataRepresentation:handle,authenticationContext:context)
        let pub=try P256.KeyAgreement.PublicKey(x963Representation:peer)
        return try read(device.sharedSecretFromKeyAgreement(with:pub),file:file)
    }
}

struct TouchStore {
    var directory=URL.applicationSupportDirectory.appendingPathComponent("CoveTwo/Touch",isDirectory:true)
    func location(_ file:URL)->URL {
        directory.appendingPathComponent(TouchRecord.binding(file).map{String(format:"%02x",$0)}.joined()+".json")
    }
    func load(_ file:URL)throws->TouchRecord {
        try JSONDecoder().decode(TouchRecord.self,from:Data(contentsOf:location(file)))
    }
    func save(_ record:TouchRecord,file:URL)throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var folder=directory
        var values=URLResourceValues();values.isExcludedFromBackup=true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(record).write(to:location(file),options:.atomic)
    }
    func remove(_ file:URL)throws {try FileManager.default.removeItem(at:location(file))}
}

extension Library {
    // Arm on main window presentation only. Locking recreates Gate within the same window.
    func windowPresented(){
        refreshLid()
        pendingWindowUnlock = CoveDefaults.promptOnLaunch && reviewPanel==nil && touchUnlockReady && !lid.down && file != nil && !opened && !creating && !busy
    }
    func takeWindowUnlock(foreground:Bool)->Bool{
        guard foreground,pendingWindowUnlock,!savingChanges else{return false}
        pendingWindowUnlock=false
        return touchUnlockReady && !lid.down && file != nil && !opened && !creating && !busy &&
            !quitWaiting && !edgeActive && vaultContext == nil
    }
    func updateTouch(){
        touchEnabled = file.map{FileManager.default.fileExists(atPath:touchStore.location($0).path)} ?? false
    }
    func disableTouch(){
        guard opened,!busy,let file else{return}
        do {try touchStore.remove(file);message("已关闭此库的 Touch ID 解锁")}
        catch {problem="未能删除本机解锁凭据，请检查文件权限。"}
        updateTouch()
    }
    func authenticateVault(enroll:Bool){
        pendingWindowUnlock=false
        guard let file,!creating,!busy,!savingChanges,!edgeActive,!quitWaiting,
              opened==enroll, enroll ? (replicaReady && !stale && !password.isEmpty) : touchUnlockReady else{return}
        let ctx=LAContext()
        ctx.localizedFallbackTitle=""
        ctx.localizedReason=enroll ? "为当前 Cove 密码库开启指纹解锁":"解锁当前 Cove 密码库"
        guard SecureEnclave.isAvailable,ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),
              ctx.biometryType == .touchID else{
            problem="Touch ID 暂不可用。请检查系统指纹设置，或使用主密码。";return
        }
        let token=session,store=touchStore
        progress="请验证 Touch ID…";busy=true;problem="";vaultContext=ctx
        Task {
            defer {ctx.invalidate();if vaultContext === ctx {vaultContext=nil}}
            do {
                guard session==token else{return}
                let record=enroll ? try TouchRecord.create(password,file:file):try store.load(file)
                let value=try await Task.detached(priority:.userInitiated){
                    try record.unlock(file,context:ctx)
                }.value
                guard session==token,self.file==file,opened==enroll else{return}
                if enroll {
                    guard value.utf8.elementsEqual(password.utf8) else{throw Failure.verify}
                    try store.save(record,file:file)
                    updateTouch();busy=false;message("已验证并开启 Touch ID")
                }else{
                    busy=false
                    perform("open",pw:value){[weak self] ok in
                        guard let self,!ok,self.session==token,self.problem==Failure.bad.rawValue else{return}
                        self.problem="指纹凭据无法打开此库，请用主密码解锁后重新设置 Touch ID。"
                    }
                }
            }catch{
                guard session==token else{return}
                busy=false
                problem=enroll ? "未完成 Touch ID 设置，原设置保持不变。":"指纹验证已取消或凭据不可用。请重试，或用主密码解锁后重新设置。"
            }
        }
    }
}

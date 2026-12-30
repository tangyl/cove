import Foundation
import CryptoKit

/// A lock discards the decrypted session. An already saved revision may still
/// be delivered to its original iCloud file while this process is running.
/// Neither the password nor the bytes of the vault are retained by the ticket.
struct EncryptedUpload:Equatable {
    let replica:VaultReplica
    let digest:SHA256.Digest
    init(_ replica:VaultReplica,_ saved:Data){
        self.replica=replica;digest=SHA256.hash(data:saved)
    }
    enum Outcome {case delivered,wait,reconcile}
    func send(backups:URL)throws->Outcome{
        guard let image=try replica.read(),let edits=image.pending,
              SHA256.hash(data:edits)==digest else{return .reconcile}
        let status=replica.status()
        guard !status.conflict else{return .reconcile}
        guard status.available else{return .wait}
        let remote=try Store.read(replica.file)
        switch image.action(remote:remote){
        case .equal:try replica.acknowledge(remote,from:image)
        case .push:try replica.publish(image,backups:backups)
        case .merge,.pull:return .reconcile
        }
        return .delivered
    }
}

extension Library{
    func resumeEncryptedUpload(){
        guard !opened,!busy,!edgeActive,!savingChanges,!mergeWriting,!quitWaiting,networkAvailable,
              !sendingCiphertext,let ticket=encryptedUpload,ticket.replica.file==file,
              ProcessInfo.processInfo.systemUptime>=retryUploadAfter else{return}
        let folder=backupDirectory
        sendingCiphertext=true
        Task{
            let outcome=await Task.detached(priority:.utility){(try? ticket.send(backups:folder)) ?? .wait}.value
            sendingCiphertext=false
            guard encryptedUpload==ticket else{if opened{refreshCloud()};return}
            if outcome != .wait{encryptedUpload=nil}
            else{retryUploadAfter=ProcessInfo.processInfo.systemUptime+15}
            if opened{refreshCloud(manual:true)}
            else if outcome == .delivered{epoch=UUID()}
        }
    }
}

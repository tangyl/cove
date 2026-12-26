import CryptoKit
import AppKit
import LocalAuthentication

@main struct TouchTests {
    @MainActor static func main() throws {
        umask(0o077)
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:tmp)}
        let store=TouchStore(directory:tmp.appendingPathComponent("Touch"))
        let a=tmp.appendingPathComponent("a/test.kdbx"),b=tmp.appendingPathComponent("b/test.kdbx")
        let secret="测试 🔑-"+UUID().uuidString
        let testKey=P256.KeyAgreement.PrivateKey()
        let record=try TouchRecord.seal(secret,file:a,handle:Data(),recipient:testKey.publicKey)
        try store.save(record,file:a)
        let path=store.location(a)
        let data=try Data(contentsOf:path)
        precondition(data.range(of:Data(secret.utf8))==nil)
        let attrs=try FileManager.default.attributesOfItem(atPath:path.path)
        precondition((attrs[.posixPermissions] as? NSNumber)?.intValue==0o600)
        let loaded=try store.load(a)
        let shared=try testKey.sharedSecretFromKeyAgreement(with:P256.KeyAgreement.PublicKey(x963Representation:loaded.peer))
        let value=try loaded.read(shared,file:a)
        precondition(value==secret && (try? loaded.read(shared,file:b))==nil)
        var bad=loaded.box;bad[0] ^= 1
        let broken=TouchRecord(handle:loaded.handle,peer:loaded.peer,box:bad)
        precondition((try? broken.read(shared,file:a))==nil)
        let model=Library()
        model.touchStore=store;model.file=a
        precondition(model.touchEnabled)
        let defaults=UserDefaults.standard
        let prefs=["promptOnLaunch","idleMinutes","clipboardSeconds"]
        defer{for key in prefs{defaults.removeObject(forKey:key)}}
        defaults.set(false,forKey:"promptOnLaunch")
        model.windowPresented();precondition(!model.takeWindowUnlock(foreground:true))
        defaults.set(10,forKey:"idleMinutes");defaults.set(30,forKey:"clipboardSeconds")
        precondition(CoveDefaults.idleMinutes==10 && CoveDefaults.clipboardSeconds==30)
        defaults.set(0,forKey:"idleMinutes");defaults.set(-1,forKey:"clipboardSeconds")
        precondition(CoveDefaults.idleMinutes==5 && CoveDefaults.clipboardSeconds==20)
        for key in prefs{defaults.removeObject(forKey:key)}
        print("PASS preference timing choices, invalid fallback and disabled startup prompt")
        model.windowPresented()
        precondition(!model.takeWindowUnlock(foreground:false))
        precondition(model.takeWindowUnlock(foreground:true))
        precondition(!model.takeWindowUnlock(foreground:true))
        model.windowPresented()
        precondition(model.takeWindowUnlock(foreground:true))
        model.windowPresented();model.lock()
        precondition(!model.takeWindowUnlock(foreground:true))
        model.creating=true;model.windowPresented()
        precondition(!model.takeWindowUnlock(foreground:true))
        model.creating=false;model.file=b;precondition(!model.touchEnabled)
        model.windowPresented();precondition(!model.takeWindowUnlock(foreground:true))
        print("PASS one prompt per foreground opening, reopen, lock, creation, disabled vault")
        model.file=a;model.opened=true
        model.vaultContext=LAContext();model.busy=true;model.password=secret
        let previous=model.session
        model.lock()
        precondition(model.vaultContext==nil && model.session != previous && !model.busy && model.password.isEmpty)
        model.opened=true;model.disableTouch()
        precondition(!model.touchEnabled && !FileManager.default.fileExists(atPath:path.path))
        let worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let runtime=try VaultSession(worker)
        let db=try runtime.request(Request(op:"create",password:secret))
        let reopened=try Store.run(Request(op:"open",password:value,blob:db.blob),worker:worker)
        precondition(!reopened.groups.isEmpty)
        print("PASS encrypted synthetic credential, permissions, path isolation, corruption, lock, disable, KDBX reopen")
    }
}

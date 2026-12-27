import AppKit
import LocalAuthentication

@main struct PINTests {
    @MainActor static func main()async throws{
        umask(0o077);alarm(100);setbuf(stdout,nil)
        let missing=LAError.Code.biometryNotAvailable.rawValue
        precondition(PINPolicy.eligible(.none,missing))
        precondition(!PINPolicy.eligible(.touchID,missing) && !PINPolicy.eligible(.none,nil))
        for code in [LAError.Code.biometryLockout,.biometryNotEnrolled,.authenticationFailed,.userCancel]{
            precondition(!PINPolicy.eligible(.none,code.rawValue))
        }
        for weak in ["","04289","０８２９５５","839674!","1234567","000000","821821","098765","9384058291038"]{
            precondition(!PINPolicy.valid(weak))
        }
        let pin="048261",next="93710648"
        precondition(PINPolicy.valid(pin) && PINPolicy.valid(next))
        print("PASS PIN format, lockout, missing enrollment and sensor policy")
        let fm=FileManager.default
        let dir=URL(fileURLWithPath:"/private/tmp").appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir);UserDefaults.standard.removeObject(forKey:"last")}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let file=dir.appendingPathComponent("pin.kdbx"),pw=UUID().uuidString+"测试"
        let empty=try Store.run(Request(op:"create",password:pw),worker:worker)
        let origin="https://example.org",secret=UUID().uuidString
        let row=Row(group:empty.groups[0].id,title:"Fixture",user:"example",secret:secret,url:origin)
        let db=try Store.run(Request(op:"edit",password:pw,blob:empty.blob,row:row),worker:worker)
        let bytes=db.blob!
        try bytes.write(to:file)
        let m=Library()
        m.file=file;m.workerURL=worker
        precondition(!m.offersPIN && m.reviewPIN==nil)
        m.testNoSensor=true
        precondition(!m.canReviewLocked && !m.canManagePIN)
        func wait()async throws{
            for _ in 0..<1500{
                if !m.busy{return}
                try await Task.sleep(nanoseconds:20_000_000)
            }
            throw Failure.invalid
        }
        m.perform("open",pw:pw)
        try await wait()
        precondition(m.opened && m.canManagePIN && !m.usingPIN)
        let local=m.local!,path=local.url(PINSession.filename)
        do{try await m.configurePIN(master:pw,newPIN:pin,repeatPIN:next);preconditionFailure()}catch PINIssue.confirm{}
        do{try await m.configurePIN(master:"wrong",newPIN:pin,repeatPIN:pin);preconditionFailure()}catch PINIssue.master{}
        precondition(!fm.fileExists(atPath:path.path))
        try await m.configurePIN(master:pw,newPIN:pin,repeatPIN:pin)
        let raw=try Data(contentsOf:path)
        precondition(raw.range(of:Data(pw.utf8))==nil && raw.range(of:Data(pin.utf8))==nil)
        let record=m.pinSession!.record
        precondition(raw.range(of:record.box)==nil && (try? record.open(pin,binding:Data([42])))==nil)
        precondition((try? Store.read(file))==bytes)
        m.lock()
        precondition(m.local==nil && m.password.isEmpty && m.quickUnlockReady && m.canReviewLocked)
        let cold=Library()
        cold.file=file;cold.testNoSensor=true;cold.workerURL=worker
        precondition(!cold.usingPIN && !cold.canReviewLocked)
        m.edgeActive=true
        let single=try await m.reviewPIN!(pin)
        m.edgeActive=false
        let fill=try LockedFill(origin:origin,file:file,worker:worker,password:single)
        precondition(fill.options.count==1 && !m.opened && m.password.isEmpty)
        fill.decline();fill.disk.finish()
        let submission=BrowserSubmission(["origin":origin,"action":"save","account":"example","password":UUID().uuidString])!
        let edit=try LockedSave(origin:origin,file:file,worker:worker,password:single,input:submission)
        precondition(edit.matches.count==1)
        edit.cancel();edit.disk.finish()
        precondition(!m.opened && m.rows.isEmpty && (try? Store.read(file))==bytes)
        print("PASS PIN opens an isolated browser fill and save snapshot without opening the main vault")
        m.unlockPIN(pin);try await wait()
        precondition(m.opened && m.usingPIN && m.password==pw)
        print("PASS encrypted local enrollment, vault binding, cold start and actual KDBX unlock")
        try await m.configurePIN(master:pw,newPIN:next,repeatPIN:next)
        m.edgeActive=true
        do{_=try await m.reviewPIN!(pin);preconditionFailure()}catch PINIssue.denied(4){}
        m.edgeActive=false
        m.lock()
        m.unlockPIN(pin);try await wait()
        precondition(m.pinSession?.remaining==3 && !m.opened)
        for n in [2,1]{
            do{_=try await m.validatePIN(pin);preconditionFailure()}catch PINIssue.denied(let left){precondition(left==n)}
        }
        do{_=try await m.validatePIN(pin);preconditionFailure()}catch PINIssue.disabled{}
        precondition(!m.usingPIN && !m.canReviewLocked && m.pinBlocked && !m.opened)
        m.unlockPIN(next)
        precondition(!m.busy && !m.opened)
        m.perform("open",pw:pw);try await wait()
        precondition(m.opened && m.usingPIN && !m.pinBlocked && m.pinSession?.remaining==5)
        print("PASS change invalidates old PIN, shared retry budget and master-only recovery")
        let pending=Task{@MainActor in try? await m.validatePIN(next)}
        while m.pinSession?.checking==false{await Task.yield()}
        do{_=try await m.validatePIN(next);preconditionFailure()}catch PINIssue.unavailable{}
        m.lock()
        let late=await pending.value
        precondition(late==nil && m.password.isEmpty && !m.opened)
        m.file=dir.appendingPathComponent("different.kdbx")
        precondition(!m.usingPIN)
        m.file=file
        precondition(!m.usingPIN)
        var broken=try Data(contentsOf:path);broken[1] ^= 1
        try broken.write(to:path)
        m.perform("open",pw:pw);try await wait()
        precondition(m.opened && !m.usingPIN && !m.localWarning.isEmpty)
        try await m.configurePIN(master:pw,newPIN:next,repeatPIN:next)
        do{try await m.configurePIN(master:"wrong",newPIN:nil,repeatPIN:"");preconditionFailure()}catch PINIssue.master{}
        try await m.configurePIN(master:pw,newPIN:nil,repeatPIN:"")
        m.lock()
        precondition(!m.usingPIN && !fm.fileExists(atPath:path.path) && (try? Store.read(file))==bytes)
        print("PASS overlapping and late approvals refused, switch clears PIN, damaged local file and disable")
        precondition(MacLid.classify(down:nil,external:true) == .unknown)
        precondition(MacLid.classify(down:false,external:true) == .open)
        precondition(MacLid.classify(down:true,external:false) == .closed)
        precondition(MacLid.classify(down:true,external:true) == .external)
        m.testNoSensor=false
        func lid(_ state:MacLid){m.testLid=state;m.refreshLid()}
        lid(.open)
        m.perform("open",pw:pw);try await wait()
        m.touchEnabled=true
        precondition(m.canManagePIN && m.requiresLid && !m.usingPIN)
        lid(.external)
        precondition(!m.usingPIN && m.reviewPIN==nil)
        lid(.open)
        try await m.configurePIN(master:pw,newPIN:pin,repeatPIN:pin)
        let scoped=m.pinSession!.record
        precondition(scoped.lidOnly==true && !m.usingPIN && m.touchUnlockReady)
        let wrongScope=PINRecord(salt:scoped.salt,box:scoped.box,lidOnly:nil)
        precondition((try? wrongScope.open(pin,binding:m.local!.binding))==nil)
        m.lock();m.touchEnabled=true
        for state in [MacLid.closed,.unknown,.open]{
            lid(state)
            precondition(!m.usingPIN && m.reviewPIN==nil && m.touchUnlockReady)
            do{_=try await m.validatePIN(pin);preconditionFailure()}catch PINIssue.unavailable{}
        }
        print("PASS onboard Touch ID preserved, explicit enrollment and lid-only record, no PIN on open, unknown or sleeping display")
        lid(.external);m.windowPresented()
        precondition(m.usingPIN && m.canReviewLocked && !m.touchUnlockReady && !m.takeWindowUnlock(foreground:true))
        let stamp=m.authRevision
        let inflight=Task{@MainActor in try? await m.validatePIN(pin)}
        while m.pinSession?.checking==false{await Task.yield()}
        lid(.open);lid(.external)
        let stale=await inflight.value
        precondition(stale==nil && !m.currentAuth(stamp))
        m.testLid = .open
        do{_=try await m.validatePIN(pin);preconditionFailure()}catch PINIssue.unavailable{}
        m.refreshLid()
        precondition(!m.usingPIN && m.touchUnlockReady && m.pinSession != nil)
        lid(.external)
        m.unlockPIN(pin);try await wait()
        precondition(m.opened && m.password==pw && m.usingPIN)
        lid(.open)
        precondition(!m.usingPIN && m.touchUnlockReady && m.pinSession != nil)
        print("PASS lid event race, live check before display notifications, closed display PIN unlock and open restores Touch ID")
        m.lock();m.touchEnabled=true
        for _ in 0..<5{
            lid(.external)
            precondition(m.usingPIN)
            let invalid=try? await m.validatePIN(next)
            precondition(invalid==nil)
            lid(.open)
        }
        m.touchEnabled=true
        precondition(m.pinBlocked && !m.quickUnlockReady && !m.canReviewLocked)
        lid(.external)
        m.perform("open",pw:pw);try await wait()
        precondition(m.usingPIN && !m.pinBlocked)
        lid(.open)
        try await m.configurePIN(master:pw,newPIN:nil,repeatPIN:"")
        lid(.external)
        precondition(!m.usingPIN && !fm.fileExists(atPath:path.path))
        m.lock();m.testNoSensor=true;lid(.unknown)
        print("PASS closing and reopening does not reset attempts, master recovery and disable while open")
        let bad=Data([0,1,2,3])
        try bad.write(to:local.url("local.kdbx"))
        m.perform("open",pw:pw);try await wait()
        precondition(m.opened && m.local==nil && !m.canManagePIN)
        await m.rebuildLocal(master:"wrong")
        precondition(m.local==nil && (try? Data(contentsOf:local.url("local.kdbx")))==bad)
        await m.rebuildLocal(master:pw)
        precondition(m.local != nil && m.canManagePIN && !m.usingPIN)
        let copies=try fm.contentsOfDirectory(at:local.root.deletingLastPathComponent(),includingPropertiesForKeys:nil)
        let old=copies.first{$0.lastPathComponent.contains(".archive-")}!
        precondition((try? Data(contentsOf:old.appendingPathComponent("local.kdbx")))==bad)
        for _ in 0..<5{
            do{try await m.configurePIN(master:"invalid",newPIN:next,repeatPIN:next);preconditionFailure()}catch PINIssue.master{}
        }
        precondition(!m.opened && !m.usingPIN && (try? Store.read(file))==bytes)
        print("PASS damaged workspace recovery requires master, archives the old folder and throttles settings")
    }
}

import Foundation
import CryptoKit

@main struct ApprovalTests{
    @MainActor static func main()async throws{
        let arguments=CommandLine.arguments
        if arguments.count==4 && arguments[1]=="--interrupt-session"{
            let disk=ApprovalDisk(URL(fileURLWithPath:arguments[2]))
            let pw=String(decoding:FileHandle.standardInput.readDataToEndOfFile(),as:UTF8.self)
            var book=try disk.load(password:pw,worker:URL(fileURLWithPath:arguments[3]))
            precondition(book.revoke()==1)
            disk.failBeforeWrite=true
            precondition((try? disk.save(book))==nil)
            _exit(29)
        }
        if arguments.count>2{Tools.cli(socketURL:URL(fileURLWithPath:arguments[1]),arguments:Array(arguments.dropFirst(2)))}
        signal(SIGPIPE,SIG_IGN);alarm(60)
        let dir=URL(fileURLWithPath:"/tmp").resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:dir)}
        let file=dir.appendingPathComponent("fictional.kdbx")
        let legacy=ToolRule(alias:"cloud-demo",allowExec:true,automaticAliyun:true)
        precondition((try? legacy.resolved(dir.path))==nil)
        let rule=try legacy.bindingProgram("aliyun")
        precondition(rule.signatureLabel != nil && rule.digest.count==64)
        var row=Row(id:"entry-1",title:"demo",secret:"fictional-secret",kind:"API Key",credential:Credential(provider:"阿里云",identifier:"fictional-id"),tool:rule)
        precondition(rule.issue(row,others:[])==nil)
        let actual=try rule.resolved(dir.path)
        precondition(actual.project==dir.path && actual.program.hasSuffix("/aliyun") && !actual.digest.isEmpty)
        let cmd=ExecCommand(alias:rule.alias,argv:["aliyun","version"])
        var resolved=row;resolved.tool=actual
        _=try ExecGrant(cmd,resolved,actual,cwd:dir.path)
        precondition((try? ExecGrant(cmd,resolved,actual,cwd:"/"))==nil)
        func entry(_ r:Row,_ a:ToolRule,_ args:[String]=["version"],_ src:[String]=["/bin/zsh"])throws->ApprovalEntry{
            try ApprovalEntry(row:r,rule:a,op:"exec",args:args,paths:src,scope:.once)
        }
        let probe=try entry(row,actual)
        // The review can consume raw arguments for local display but never the
        // bound credential value. Only an explicit selection can arm persistence.
        let display=TouchRequest.command(cmd,op:"exec",rule:actual,caller:nil,shortcut:"cove",row:resolved,
            file:file,remember:true,error:"")
        precondition(display.command=="cove cloud-demo version" && display.canRemember)
        precondition(!String(describing:display).contains(row.secret))
        let agent=TouchRequest.command(nil,op:"agent",rule:actual,caller:nil,shortcut:"no",row:resolved,
            file:file,remember:true,error:"")
        precondition(!agent.canRemember && agent.command=="cove agent cloud-demo")
        let run=TouchRequest.command(nil,op:"run",rule:actual,caller:nil,shortcut:"no",row:resolved,
            file:file,remember:true,error:"offline")
        precondition(!run.canRemember && run.command=="cove run cloud-demo")
        let single=ReviewState(agent)
        let initial=single.scan!
        single.select(.permanent)
        single.confirm(.permanent)
        precondition(single.scope == .once && single.scan===initial)
        var decisions=[ApprovalScope?]()
        single.finish={decisions.append($0)}
        single.complete(initial,verified:true)
        single.complete(initial,verified:true)
        precondition(decisions==[.once] && single.ended && single.scan==nil)
        for value in [ApprovalScope.session,.quarter,.hour,.permanent]{
            let s=ReviewState(display)
            s.finish={decisions.append($0)}
            let first=s.scan!
            s.select(value)
            s.complete(first,verified:true)
            s.confirm(.once)
            precondition(!s.ended && s.scan==nil)
            s.confirm(value)
            let next=s.scan!
            precondition(next.context !== first.context && next.scope==value)
            s.select(.once)
            let final=s.scan!
            s.complete(first,verified:true)
            s.complete(next,verified:true)
            precondition(!s.ended && s.scan===final)
            s.select(value)
            s.confirm(value)
            s.complete(s.scan!,verified:true)
            precondition(decisions.last==value)
        }
        for cancel in [true,false] {
            let denied=ReviewState(display)
            denied.finish={decisions.append($0)}
            let attempt=denied.scan!
            if cancel{denied.cancel()}else{denied.complete(attempt,verified:false)}
            denied.complete(attempt,verified:true)
            precondition(denied.ended && denied.scan==nil && decisions.last! == nil)
        }
        precondition(decisions.count==7)
        print("PASS one-shot biometric decisions, explicit durations, rejection and stale context isolation")
        precondition(TouchRequest.timeout==300)
        for scope in ApprovalScope.allCases {
            let pending=ReviewState(display)
            if scope != .once{pending.select(scope);pending.confirm(scope)}
            let stale=pending.scan!
            pending.pause();pending.pause()
            pending.complete(stale,verified:true)
            precondition(!pending.ended && pending.paused && pending.scan==nil && pending.scope==scope)
            pending.resume()
            if scope != .once{
                precondition(pending.scan==nil)
                pending.confirm(scope)
            }
            let fresh=pending.scan!
            precondition(fresh.context !== stale.context && !pending.paused && fresh.scope==scope)
            pending.complete(stale,verified:true)
            precondition(!pending.ended)
            pending.complete(fresh,verified:true)
            precondition(pending.ended)
        }
        let dismissed=ReviewState(agent)
        dismissed.pause();dismissed.cancel();dismissed.resume()
        precondition(dismissed.scan==nil && dismissed.ended)
        print("PASS focus pause invalidates scans, requires a new confirmation and cannot resurrect a cancelled request")
        // Arbitrary values never enter the journal, even when they look harmless.
        let marker="private-"+UUID().uuidString
        var gh=actual;gh.alias="gh";gh.program="/opt/homebrew/bin/gh"
        func summary(_ args:[String],_ tool:ToolRule)->CommandSummary{
            CommandSummary(op:"exec",rule:tool,args:args)
        }
        let publish=summary(["release","create",marker,"--repo",marker,"--title="+marker,"--draft"],gh)
        precondition(publish.text=="cove gh release create [隐藏 1 项] --repo [隐藏] --title [隐藏] --draft")
        precondition(summary(["api","user"],gh).text=="cove gh api user")
        precondition(summary(["repo list"],gh).text=="cove gh [隐藏 1 项]")
        var glab=gh;glab.alias="work";glab.program="/usr/local/bin/glab"
        precondition(summary(["repo","list","--hostname",marker],glab).text=="cove work repo list --hostname [隐藏]")
        var custom=gh;custom.alias="tool";custom.program="/usr/local/bin/service"
        precondition(summary(["api","user",marker],custom).text=="cove tool [隐藏 3 项]")
        for input in [
            ["api",marker,"-H","Authorization: Bearer "+marker],["api","user?token="+marker],
            ["api","-f","body="+marker,"--input","/"+marker],["api","graphql","-f","query="+marker],
            ["release","create",marker,"--notes-file",marker],["api","-H"+marker],
            ["--token",marker],["auth","login","--password="+marker],["repo","list","--",marker],
            ["api","--"+marker,"--help"],[marker+"@example.test"],["issue","create","--body",marker+"\nend"],
            ["api","https://user:"+marker+"@example.test/"],["api","-X","--draft","--field="+marker],
            ["api","--new-unknown",marker],["api","@"+marker,"",marker],Array(repeating:marker,count:500)
        ]{
            let text=summary(input,gh).text
            precondition(!text.contains(marker) && text.utf8.count<512)
        }
        let one=try entry(row,actual,["sts","GetCallerIdentity","--token",marker])
        let two=try entry(row,actual,["sts","GetCallerIdentity","--token",marker+"-other"])
        precondition(one.command==two.command && one.target != two.target)
        var logged=ApprovalBook()
        logged.remember(one.granting(.permanent))
        precondition(logged.match(one) == .permanent && logged.match(two)==nil)
        for outcome in [AuditResult.allowed,.blocked,.denied,.failed,.done] {
            logged.record(gh.alias,"模拟调用","test",dir.path,result:outcome,command:publish)
        }
        logged.record("site","填充","browser","",area:.browser,command:publish)
        precondition(logged.events.first?.command == nil)
        let encodedLog=try JSONEncoder().encode(logged)
        precondition(!String(decoding:encodedLog,as:UTF8.self).contains(marker))
        print("PASS redaction for known and unknown commands, URLs, headers, values, paths, variable data and exact grant matching")
        var b=ApprovalBook()
        b.remember(probe);precondition(b.match(probe)==nil)
        b.remember(probe.granting(.session));precondition(b.match(probe) == .session)
        var other=actual;other.project="/"
        var changed=actual;changed.digest="changed"
        var rotated=row;rotated.secret="rotated"
        for miss in try [entry(row,other),entry(row,changed),entry(rotated,actual),entry(row,actual,["version","--help"]),entry(row,actual,["version"],["/bin/bash"])]{
            precondition(b.match(miss)==nil)
        }
        let key=SymmetricKey(size:.bits256),binding=TouchRecord.binding(file)
        let unlocked=try ApprovalBook.read(b.sealed(key,binding:binding),key:key,binding:binding)
        precondition(unlocked.grants.isEmpty)
        b.remember(probe.granting(.permanent))
        for _ in 1...510{b.record(rule.alias,"允许","/bin/zsh",dir.path)}
        for scope in [ApprovalScope.quarter,.hour]{
            let timed=probe.granting(scope)
            let duration=scope.duration!
            precondition(timed.active(at:timed.when.addingTimeInterval(duration-1)))
            precondition(!timed.active(at:timed.when.addingTimeInterval(duration)))
            precondition(!timed.active(at:timed.when.addingTimeInterval(-1)))
            precondition(!timed.active(at:timed.when,uptime:ProcessInfo.processInfo.systemUptime+duration))
            var temp=ApprovalBook()
            temp.remember(timed)
            precondition(temp.match(probe)==scope)
            let persisted=try ApprovalBook.read(temp.sealed(key,binding:binding),key:key,binding:binding)
            precondition(persisted.grants.isEmpty)
        }
        print("PASS session-only deadlines, clock rollback and timeout")
        let data=try b.sealed(key,binding:binding)
        precondition(data.range(of:Data(rule.alias.utf8))==nil)
        var restored=try ApprovalBook.read(data,key:key,binding:binding)
        precondition(restored.match(probe) == .permanent && restored.events.count==ApprovalBook.historyLimit)
        precondition((try? ApprovalBook.read(data,key:key,binding:Data()))==nil)
        var corrupt=data;corrupt[13] ^= 1
        precondition((try? ApprovalBook.read(corrupt,key:key,binding:binding))==nil)
        restored.prune([rotated]);precondition(restored.grants.isEmpty && restored.events.first?.outcome == .revoked)
        b.grants.removeAll{$0.id==probe.id};precondition(b.match(probe)==nil)
        print("PASS exact arguments, directory, executable, caller, rotation, once, session, persistence, revocation, audit cap, cross-vault isolation")
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),pw=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        row.id="";row.group=db.groups[0].id
        let saved=try Store.run(Request(op:"edit",password:pw,blob:db.blob,row:row),worker:worker)
        let r=try Store.run(Request(op:"open",password:pw,blob:saved.blob),worker:worker).rows[0]
        precondition(r.tool==rule)
        let m=Library();m.file=file;m.opened=true;m.rows=[r]
        m.syncShortcuts([r],file:file)
        precondition(m.resolveShortcut(rule.alias)["program"]=="aliyun")
        precondition(!m.approvalsLoaded && m.approvalDisk==nil)
        m.workerURL=worker;m.password=pw
        let old=dir.appendingPathComponent("legacy.dat")
        let untouched=Data("legacy".utf8)
        try untouched.write(to:old)
        async let loadOne:Void=m.loadApprovals()
        async let loadTwo:Void=m.loadApprovals()
        _=await (loadOne,loadTwo)
        weak var first=m.approvalDisk
        precondition(first != nil && m.approvals.grants.isEmpty && m.approvalError.isEmpty)
        let keyFile=first!.keyFile,location=first!.location
        let keyBlob=try Data(contentsOf:keyFile)
        let keyRows=try Store.run(Request(op:"open",password:pw,blob:keyBlob),worker:worker).rows
        precondition(keyRows.count==1 && keyRows[0].kind=="LocalKey")
        precondition(keyBlob.range(of:Data(keyRows[0].secret.utf8))==nil)
        // Reproduce the v4.8.0 schema using only the temporary fixture's local key.
        let localKey=SymmetricKey(data:Data(base64Encoded:keyRows[0].secret)!)
        var legacyObject=try JSONSerialization.jsonObject(with:encodedLog) as! [String:Any]
        var oldList=legacyObject["grants"] as! [[String:Any]]
        oldList[0].removeValue(forKey:"redacted")
        oldList[0]["command"]="aliyun sts GetCallerIdentity --token "+marker
        legacyObject["grants"]=oldList
        let oldJSON=try JSONSerialization.data(withJSONObject:legacyObject)
        let oldBox=try AES.GCM.seal(oldJSON,using:localKey,authenticating:first!.binding).combined!
        try oldBox.write(to:location,options:.atomic)
        first!.finish()
        let migrator=ApprovalDisk(file)
        let migrated=try migrator.load(password:pw,worker:worker)
        precondition(migrated.match(one) == .permanent && migrated.match(two)==nil)
        precondition(migrated.grants.first?.id==one.id && migrated.events.count==logged.events.count)
        let rewritten=try Data(contentsOf:location)
        let sanitized=try AES.GCM.open(AES.GCM.SealedBox(combined:rewritten),using:localKey,authenticating:first!.binding)
        precondition(!String(decoding:sanitized,as:UTF8.self).contains(marker))
        let fresh=try ApprovalBook.read(rewritten,key:localKey,binding:first!.binding)
        precondition(!fresh.needsRewrite && fresh.match(one) == .permanent && fresh.events[1].command==publish)
        print("PASS legacy grant display cleanup on disk, stable grant IDs, safe command readback and preserved exact match")
        var durable=b;durable.remember(probe.granting(.permanent))
        try migrator.save(durable);try migrator.save(durable)
        migrator.finish()
        _=try first!.load(password:pw,worker:worker)
        let after=try Data(contentsOf:keyFile)
        precondition(after==keyBlob)
        await m.loadApprovals()
        precondition(first===m.approvalDisk)
        m.file=dir.appendingPathComponent("another.kdbx")
        precondition(first==nil && !m.approvalsLoaded)
        m.file=file
        let reader=ApprovalDisk(file)
        precondition((try? reader.load(password:"wrong",worker:worker))==nil)
        let existing=try reader.load(password:pw,worker:worker)
        precondition(existing.events.count==ApprovalBook.historyLimit && existing.match(probe) == .permanent)
        let still=try Data(contentsOf:old)
        precondition(still==untouched && !FileManager.default.fileExists(atPath:file.path))
        try reader.reset()
        precondition(!FileManager.default.fileExists(atPath:keyFile.path) && !FileManager.default.fileExists(atPath:location.path))
        await m.loadApprovals()
        weak var sessionDisk=m.approvalDisk
        precondition(sessionDisk != nil && m.approvals.grants.isEmpty)
        print("PASS local-only KDBX, no primary write, wrong password, encrypted persistence, unchanged key file, reset and vault switch")
        let socket=dir.appendingPathComponent("client.sock")
        m.bytes=saved.blob;try saved.blob!.write(to:file)
        var chain=[String](),pid=getpid()
        while chain.count<8,let info=Caller.ProcessInfo(pid){chain.append(info.path);pid=info.parent}
        let approval=try entry(r,actual,["version"],chain)
        m.approvals.remember(approval.granting(.session));m.approvalsLoaded=true
        try LocalLink.start(socket){handle in
            guard let msg=try? PipeIO.read(handle) else{return}
            let done=DispatchSemaphore(value:0)
            Task{@MainActor in
                defer{done.signal()}
                if msg["action"]=="resolve"{try? PipeIO.send(m.resolveShortcut(rule.alias),handle)}
                else if msg["action"]=="auth"{await m.cliRequest(msg,handle)}
                else{await m.useTool(msg,connection:handle)}
            }
            done.wait()
        }
        func invoke(_ words:[String])async throws->(Int32,String,String){
            try await Task.detached{()->(Int32,String,String) in
                let p=Process(),out=Pipe(),err=Pipe()
                p.executableURL=URL(fileURLWithPath:arguments[0]);p.currentDirectoryURL=dir
                p.arguments=[socket.path,rule.alias]+words;p.standardOutput=out;p.standardError=err
                try p.run();p.waitUntilExit()
                return (p.terminationStatus,String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self),String(decoding:err.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self))
            }.value
        }
        let result=try await invoke(["version"])
        precondition(result.0==0 && result.1.contains(".") && result.2.contains("匹配授权") && !result.2.contains("fictional-secret"))
        precondition(m.approvals.events.first?.action=="自动批准 · 本次解锁")
        let record=m.approvals.events[0]
        precondition(record.grantID==approval.id && record.digest==rule.digest && record.program==rule.program)
        let metadata=try JSONEncoder().encode(record)
        precondition(!String(decoding:metadata,as:UTF8.self).contains("fictional-secret") && record.command?.text=="cove cloud-demo version")
        print("PASS signed alias through Library, automatic approval, exec of aliyun version and audit")
        let words=["configure","--help"]
        let helpGrant=try entry(r,actual,words,chain).granting(.session)
        m.approvals.remember(helpGrant)
        let help=try await invoke(words)
        precondition(help.0==0 && help.2.contains("匹配授权") && m.approvals.events.first?.grantID==helpGrant.id)
        _=m.approvals.revoke(id:helpGrant.id)
        let exportRequest=["configure","get",marker]
        let stale=try entry(r,actual,exportRequest,chain)
        m.approvals.remember(stale.granting(.session))
        let rejection=try await invoke(exportRequest)
        precondition(rejection.0 != 0 && rejection.1.isEmpty && rejection.2.contains("已拒绝"))
        precondition(m.approvals.events.first?.outcome == .blocked && m.approvals.events.first?.action==CommandAccess.deny.label)
        precondition(!(m.approvals.events.first?.command?.text ?? "").contains(marker))
        _=m.approvals.revoke(id:stale.id)
        m.approvalDisk!.failBeforeWrite=true
        let failure=try await invoke(["version"])
        precondition(failure.0 != 0 && failure.1.isEmpty && failure.2.contains("未交付凭据"))
        precondition(!m.approvalError.isEmpty)
        m.approvalDisk!.failBeforeWrite=false
        m.clearApprovalSession()
        await m.loadApprovals()
        precondition(m.approvalError.isEmpty)
        sessionDisk=m.approvalDisk
        print("PASS policy precedes remembered grant, audit failure blocks credential handoff")
        func auth(_ args:[String])async throws->(Int32,String){
            try await Task.detached{
                let p=Process(),log=Pipe()
                p.executableURL=URL(fileURLWithPath:arguments[0]);p.arguments=[socket.path,"cove","auth"]+args
                p.standardOutput=log;p.standardError=log
                try p.run();p.waitUntilExit()
                return (p.terminationStatus,String(decoding:log.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self))
            }.value
        }
        var grantBook=m.approvals
        grantBook.remember(approval.granting(.permanent))
        m.storeApprovals(grantBook)
        let grants=try await auth(["list"])
        precondition(grants.0==0 && grants.1.contains(approval.id.uuidString) && !grants.1.contains("fictional-secret") && !grants.1.contains("version"),grants.1)
        let transient=try entry(r,actual,["other"]).granting(.hour)
        m.approvals.remember(transient)
        let removeTemps=try await auth(["revoke","--temporary"])
        precondition(removeTemps.0==0 && m.approvals.grants.count==1 && m.approvals.grants[0].id==approval.id)
        let invalid=try await auth(["revoke",UUID().uuidString])
        precondition(invalid.0 != 0 && m.approvals.grants.count==1)
        let revoke=try await auth(["revoke",approval.id.uuidString])
        precondition(revoke.0==0 && m.approvals.grants.isEmpty && m.approvals.events.first?.outcome == .revoked,revoke.1)
        m.managingApprovals=true;m.setPaused(.command,true);m.managingApprovals=false
        let peer=Library();peer.file=file
        precondition(peer.paused(.command) && !peer.paused(.browser))
        peer.file=old;precondition(!peer.paused(.command))
        await m.useTool(["alias":rule.alias,"action":"run","cwd":dir.path])
        precondition(m.approvals.events.first?.outcome == .blocked)
        precondition(m.approvals.events.first?.command?.text=="cove run cloud-demo")
        let privateRequest=ExecCommand(alias:rule.alias,argv:["aliyun","sts","GetCallerIdentity","--token",marker])
        await m.useTool(["alias":rule.alias,"action":"exec","cwd":dir.path,"argv":try privateRequest.encoded()])
        let blocked=m.approvals.events[0]
        precondition(blocked.outcome == .blocked && blocked.command?.text==one.command)
        let snapshot=try JSONEncoder().encode(m.approvals)
        precondition(!String(decoding:snapshot,as:UTF8.self).contains(marker))
        m.managingApprovals=true;m.setPaused(.command,false);m.setPaused(.browser,true);m.managingApprovals=false
        let site="https://web.example.com"
        precondition(m.popupAccounts(site)["accounts"]==nil && m.locateWebsite(site,edit:true)["error"] != nil)
        let pipe=Pipe()
        await m.handleEdge(site,false,pipe.fileHandleForWriting)
        let refused=try PipeIO.read(pipe.fileHandleForReading)
        precondition(refused["error"]?.contains("暂停")==true && m.approvals.events.first?.outcome == .blocked && m.approvals.events.first?.alias==site)
        m.managingApprovals=true;m.setPaused(.browser,false);m.managingApprovals=false
        precondition(m.popupAccounts(site)["accounts"] != nil)
        let disk=try ApprovalDisk(file).inspect(password:pw,worker:worker)
        precondition(disk.grants.isEmpty && disk.events.contains{$0.channel == .browser && $0.alias==site})
        let sealedJournal=try Data(contentsOf:location)
        let primary=try Data(contentsOf:file)
        precondition(sealedJournal.range(of:Data(site.utf8))==nil && primary==saved.blob)
        let legacyJSON=Data(#"{"grants":[],"events":[{"id":"00000000-0000-0000-0000-000000000001","date":1234,"alias":"demo","action":"已拒绝","source":"Cove","directory":""}]}"#.utf8)
        let book=try JSONDecoder().decode(ApprovalBook.self,from:legacyJSON)
        precondition(book.events.first?.outcome == .denied && book.events.first?.channel == .command)
        print("PASS parallel journal load, local per-vault pause, Edge refusal, redaction, encrypted disk readback, legacy audit decoding")
        print("PASS auth list redaction, exact revoke, durable readback and audit")
        // Faults are injected only into this test vault. CLI must not report
        // success or "not found" for a write that could not be confirmed.
        var permanent=m.approvals
        permanent.remember(approval.granting(.permanent))
        precondition(m.storeApprovals(permanent))
        let originalJournal=try Data(contentsOf:location)
        sessionDisk!.failBeforeWrite=true
        let refusedRevoke=try await auth(["revoke",approval.id.uuidString])
        precondition(refusedRevoke.0 != 0 && refusedRevoke.1.contains("撤销未能确认"))
        precondition(!m.approvalError.isEmpty && m.pendingRevocation != nil)
        precondition(m.approvals.active.count==1 && m.approvals.events.count==permanent.events.count)
        let untouchedJournal=try Data(contentsOf:location)
        precondition(originalJournal==untouchedJournal)
        m.retryRevocation()
        precondition(!m.approvalError.isEmpty && m.pendingRevocation != nil)
        sessionDisk!.failBeforeWrite=false
        m.retryRevocation()
        precondition(m.approvalError.isEmpty && m.approvals.grants.isEmpty && m.pendingRevocation==nil)
        let afterRetry=try ApprovalDisk(file).inspect(password:pw,worker:worker)
        precondition(afterRetry.grants.isEmpty && afterRetry.events.first?.outcome == .revoked)
        print("PASS failed CLI revoke, no false success, repeated failure, retry and verified disk result")

        // An atomic replacement can succeed even if readback subsequently fails.
        // Keep unrelated grants intact when retrying the exact original removal.
        let secondGrant=try entry(r,actual,["version","--help"],chain).granting(.permanent)
        permanent=m.approvals
        permanent.remember(approval.granting(.permanent));permanent.remember(secondGrant)
        precondition(m.storeApprovals(permanent))
        sessionDisk!.failBeforeReadback=true
        precondition(m.revoke(id:approval.id)==0 && !m.approvalError.isEmpty)
        sessionDisk!.failBeforeReadback=false
        m.retryRevocation()
        precondition(m.approvalError.isEmpty && m.approvals.grants.map({$0.id})==[secondGrant.id])
        let sameVault=ApprovalDisk(file)
        precondition((try? sameVault.load(password:pw,worker:worker))==nil)
        precondition((try? sameVault.reset())==nil)
        m.clearApprovalSession()
        await m.loadApprovals()
        precondition(m.approvalError.isEmpty && m.approvals.match(secondGrant) == .permanent)
        print("PASS failed readback, selective retry, exclusive access, clean session reopen")

        // Revocation attempted while the journal cannot be replaced. Lock and
        // instantiate a new Library, with no shared in-memory failure state.
        m.approvalDisk!.failBeforeWrite=true
        precondition(m.revoke()==0 && !m.approvalError.isEmpty)
        m.clearApprovalSession()
        let reopened=Library()
        reopened.file=file;reopened.opened=true;reopened.rows=[r];reopened.password=pw;reopened.workerURL=worker
        await reopened.loadApprovals()
        precondition(reopened.approvalDisk?.needsRecovery==true && !reopened.approvalError.isEmpty)
        precondition(reopened.approvals.active.isEmpty && reopened.approvals.match(secondGrant)==nil)
        let auditID=reopened.approvals.events.first!.id
        reopened.approvalDisk!.failBeforeWrite=true
        reopened.discardInterruptedGrants()
        precondition(!reopened.approvalError.isEmpty && reopened.approvalDisk!.needsRecovery)
        reopened.clearApprovalSession()
        await reopened.loadApprovals()
        precondition(reopened.approvals.grants.isEmpty && reopened.approvalDisk!.needsRecovery)
        reopened.discardInterruptedGrants()
        precondition(reopened.approvalError.isEmpty && !reopened.approvalDisk!.needsRecovery)
        reopened.clearApprovalSession()
        await reopened.loadApprovals()
        precondition(reopened.approvalError.isEmpty && reopened.approvals.grants.isEmpty)
        precondition(reopened.approvals.events.contains{$0.id==auditID})
        reopened.clearApprovalSession()
        let useMode=try FileManager.default.attributesOfItem(atPath:location.path)[.posixPermissions] as? Int
        precondition(useMode==0o600)
        print("PASS failed bulk revocation across reopen, repeated isolation, explicit recovery, audit retained and mode 0600")

        // A process disappearing without calling finish must not leave a clean
        // marker. Use a separate process with a mocked vault, no user credentials.
        await m.loadApprovals()
        var beforeCrash=m.approvals
        beforeCrash.remember(secondGrant)
        precondition(m.storeApprovals(beforeCrash))
        m.clearApprovalSession()
        let child=Process()
        child.executableURL=URL(fileURLWithPath:arguments[0])
        child.arguments=["--interrupt-session",file.path,worker.path]
        let input=Pipe();child.standardInput=input
        try child.run()
        try input.fileHandleForWriting.write(contentsOf:Data(pw.utf8))
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        precondition(child.terminationStatus==29)
        await m.loadApprovals()
        precondition(!m.approvalError.isEmpty && m.approvalDisk?.needsRecovery==true && m.approvals.grants.isEmpty)
        m.discardInterruptedGrants()
        precondition(m.approvalError.isEmpty)
        print("PASS abrupt child process exit, inherited grants quarantined")
        m.lock()
        precondition(sessionDisk==nil && m.approvals.grants.isEmpty && !m.approvalsLoaded && !m.opened)
        print("PASS alias-only KDBX roundtrip, automatic CLI, lock reset")
    }
}

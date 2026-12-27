import AppKit

/// Synthetic login records, real signed peer validation, no production socket,
/// no Touch ID hardware, and no connection to a live browser or website.
@main struct BrowserFillTests{
    @MainActor static func main(){
        umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(125);setbuf(stdout,nil)
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task{@MainActor in
            do{try await run();exit(0)}catch{print("FAIL browser test",error);exit(1)}
        }
        app.run()
    }
    @MainActor static func run()async throws{
        let fm=FileManager.default
        let dir=URL(fileURLWithPath:"/tmp").resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let socket=dir.appendingPathComponent("peer.sock"),file=dir.appendingPathComponent("mock.kdbx")
        let worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let password=UUID().uuidString,secret=UUID().uuidString
        let one="https://login.example.net",wild="https://svc.example.org",both="https://login.example.org"
        var db=try Store.run(Request(op:"create",password:password),worker:worker)
        for (name,url) in [("primary",one),("other",both)]{
            var row=Row(group:db.groups[0].id,title:"Example",user:name,secret:secret+name,url:url)
            if name=="primary"{row.loginDomains=LoginDomains(include:["*.example.org"],exclude:["blocked.example.org"])}
            db=try Store.run(Request(op:"edit",password:password,blob:db.blob,row:row),worker:worker)
        }
        let bytes=db.blob!
        try bytes.write(to:file)
        let model=Library()
        model.file=file;model.workerURL=worker;model.touchEnabled=true
        var checks=0
        model.testBrowserUnlock={_ in checks+=1;return password}
        model.testBrowserInFront={true}
        let gate=NSWindow(contentRect:NSMakeRect(0,0,200,200),styleMask:.titled,backing:.buffered,defer:false)
        gate.alphaValue=0
        // A nonactivating panel can temporarily have AppKit keyboard
        // focus. Check the system's frontmost app, not NSApp.isActive.
        let wasActive=NSRunningApplication.current.isActive
        let front=NSWorkspace.shared.frontmostApplication?.processIdentifier
        try LocalLink.start(socket){peer in
            guard let request=try? PipeIO.read(peer),let origin=request["origin"] else{return}
            let done=DispatchSemaphore(value:0)
            Task{@MainActor in
                await model.handleEdge(origin,request["action"]=="prepare",peer)
                done.signal()
            }
            done.wait()
        }
        func call(_ origin:String,_ action:String="fill")->Task<Msg,Error>{
            Task.detached{
                let client=try LocalLink.link(socket)
                defer{try? client.close()}
                try PipeIO.send(["origin":origin,"action":action],client)
                return try PipeIO.read(client)
            }
        }
        func checkLocked(){
            precondition(!model.opened && model.password.isEmpty && model.bytes==nil && model.engine==nil)
            precondition(!model.edgeActive && model.edgeContext==nil && model.fillPanel==nil && model.rows.isEmpty && model.approvalDisk==nil)
            precondition(!gate.isVisible && NSRunningApplication.current.isActive==wasActive)
        }
        func waitForPanel(line:Int = #line)async throws->FillPanel{
            for _ in 0..<500{
                if let panel=model.fillPanel,panel.isVisible,panel.isKeyWindow{
                    try await Task.sleep(nanoseconds:120_000_000)
                    guard model.fillPanel===panel,panel.isKeyWindow else{continue}
                    print("panel size",panel.frame.size,"key",panel.isKeyWindow,"app raised",NSRunningApplication.current.isActive)
                    precondition(!gate.isVisible && NSRunningApplication.current.isActive==wasActive && panel.styleMask.contains(.nonactivatingPanel))
                    precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier==front)
                    precondition(panel.frame.width>=400 && panel.frame.height>140 && panel.frame.height<750)
                    return panel
                }
                try await Task.sleep(nanoseconds:40_000_000)
            }
            print("No key panel at line",line,"pending",model.edgeActive,"visible",model.fillPanel?.isVisible==true,"same foreground",NSWorkspace.shared.frontmostApplication?.processIdentifier==front)
            throw Failure.invalid
        }
        model.touchEnabled=false
        let prepare=try await call(one,"prepare").value
        model.touchEnabled=true
        let rejected=try await call("http://login.example.net").value
        precondition(prepare["error"] != nil && rejected["error"] != nil && checks==0)
        precondition(model.popupAccounts(one)["accounts"]==nil)
        model.touchEnabled=false
        let off=try await call(one).value
        precondition(off["error"] != nil && checks==0)
        model.touchEnabled=true
        let direct=try await call(one).value
        precondition(direct==["origin":one,"account":"primary","password":secret+"primary"] && checks==1)
        checkLocked()
        print("PASS locked direct fill, no account list, insecure origin, missing Touch ID and unauthorized writes refused")
        let first=db.rows.first(where:{$0.user=="primary"})!.id
        let pending=call(wild)
        let panel=try await waitForPanel()
        panel.testPick(first)
        let response=try await pending.value
        precondition(response["account"]=="primary" && response["origin"]==wild)
        checkLocked()
        let multiple=call(both)
        let picker=try await waitForPanel()
        picker.cancelOperation(nil)
        let cancelled=try await multiple.value
        precondition(cancelled["error"] != nil && cancelled["password"]==nil)
        checkLocked()
        print("PASS wildcard requires a picker, mixed exact and shared matches can be cancelled without activating Cove")
        let changed=call(wild)
        let changedPanel=try await waitForPanel()
        try Data([4,8,9]).write(to:file)
        changedPanel.testPick(first)
        let stale=try await changed.value
        precondition(stale["error"] != nil && stale["password"]==nil)
        try bytes.write(to:file)
        checkLocked()
        var foregroundChecks=0
        model.testBrowserInFront={foregroundChecks+=1;return foregroundChecks==1}
        let away=try await call(one).value
        precondition(away["error"] != nil && away["password"]==nil)
        model.testBrowserInFront={true}
        let excluded=try await call("https://blocked.example.org").value
        precondition(excluded["error"] != nil && excluded["password"]==nil)
        checkLocked()
        print("PASS changed vault, departed browser, and excluded host refuse delivery")
        var fds=[Int32](repeating:0,count:2)
        precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&fds)==0)
        let local=FileHandle(fileDescriptor:fds[0],closeOnDealloc:true)
        defer{close(fds[1])}
        for mode in ["audit","stale","automatic","closed"]{
            let fill=try LockedFill(origin:mode=="automatic" ? wild:one,file:file,worker:worker,password:password)
            if mode=="audit"{fill.disk.failBeforeWrite=true}
            if mode=="closed"{shutdown(fds[1],SHUT_RDWR)}
            var valid=0
            do{
                try fill.deliver(nil,to:local){valid+=1;return mode != "stale" || valid<2}
                preconditionFailure("unexpected delivery")
            }catch{}
            do{try fill.deliver(first,to:local){true};preconditionFailure("replay")}catch{}
            fill.disk.finish()
            if mode != "closed"{precondition(LocalLink.waiting(FileHandle(fileDescriptor:fds[1],closeOnDealloc:false)))}
        }
        let history=try ApprovalDisk(file).inspect(password:password,worker:worker)
        precondition(history.events.filter{$0.area == .browser && $0.outcome == .done}.count==2)
        precondition(!String(describing:history).contains(secret) && history.grants.isEmpty)
        print("PASS audit failure, stale caller, automatic wildcard, disconnect and replay rejected, no secrets or grants in journal")
        var pipes=[Int32](repeating:0,count:2)
        precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&pipes)==0)
        let reader=FileHandle(fileDescriptor:pipes[0],closeOnDealloc:true)
        let question=Task{
            await model.browserPrompt("更新 KDBX 密码？",origin:one,vault:"mock.kdbx",info:"请确认网站已接受新密码。",view:nil,action:"确认保存",connection:reader)
        }
        _=try await waitForPanel()
        close(pipes[1])
        let answer=await question.value
        precondition(!answer)
        checkLocked()
        print("PASS nonactivating save prompt, peer exit closes the panel")
        var pair=[Int32](repeating:0,count:2)
        precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&pair)==0)
        defer{close(pair[1])}
        let control=FileHandle(fileDescriptor:pair[0],closeOnDealloc:true)
        let user=NSTextField(frame:NSMakeRect(0,0,350,26))
        let confirm=Task{
            await model.browserPrompt("补充登录账号",origin:one,vault:"mock.kdbx",info:"请填写本次登录的账号。",view:user,action:"继续",connection:control)
        }
        let form=try await waitForPanel()
        precondition(user.window===form && user.currentEditor() != nil)
        let buttons=form.contentView!.subviews.flatMap{$0.subviews}.compactMap{$0 as? NSButton}
        let button=buttons.first{$0.title=="继续"}!
        button.performClick(nil)
        let accepted=await confirm.value
        precondition(accepted)
        checkLocked()
        print("PASS browser input takes keyboard focus without bringing the vault forward")

        let binding=Data(UUID().uuidString.utf8),pin="039427",touchCount=checks
        model.testNoSensor=true;model.touchEnabled=false
        model.pinSession=PINSession(try PINRecord.seal(password,pin:pin,binding:binding),binding:binding)
        let pinRequest=call(one)
        for answer in ["728594",pin]{
            let prompt=try await waitForPanel()
            let field=prompt.contentView!.subviews.compactMap{$0 as? NSSecureTextField}.first!
            precondition(field.currentEditor() != nil && field.stringValue.isEmpty)
            field.stringValue=answer
            prompt.contentView!.subviews.flatMap{$0.subviews}.compactMap{$0 as? NSButton}.first{$0.title=="验证"}!.performClick(nil)
        }
        let delivered=try await pinRequest.value
        precondition(checks==touchCount && delivered==direct && model.pinSession?.remaining==5)
        checkLocked()
        let cancelledPIN=call(one)
        let pinPanel=try await waitForPanel()
        pinPanel.cancelOperation(nil)
        let denied=try await cancelledPIN.value
        precondition(denied["password"]==nil && denied["error"] != nil)
        checkLocked()
        print("PASS native PIN retry and cancellation, exact fill with the main vault locked")
        model.testNoSensor=false;model.touchEnabled=true
        model.testLid = .external;model.refreshLid()
        model.pinSession=PINSession(try PINRecord.seal(password,pin:pin,binding:binding,lidOnly:true),binding:binding)
        let lidRequest=call(one)
        let firstPanel=try await waitForPanel()
        precondition(firstPanel.contentView!.subviews.contains(where:{$0 is NSSecureTextField}))
        model.testLid = .open;model.refreshLid()
        let refused=try await lidRequest.value
        precondition(refused["password"]==nil && refused["error"] != nil && !model.usingPIN && model.touchUnlockReady)
        checkLocked()
        let back=try await call(one).value
        precondition(back==direct && checks==touchCount+1)
        checkLocked()
        print("PASS opening the lid cancels pending PIN fill, next request follows Touch ID")

    }
}

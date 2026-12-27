import AppKit

// Use the real native socket frames and nonactivating panels. Tests replace
// only the biometric unlock and the foreground browser predicate.
@main struct BrowserSaveTests {
    @MainActor static func main(){
        umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(150);setbuf(stdout,nil)
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task{@MainActor in
            do{try await run();exit(0)}catch{print("FAIL browser save",error);exit(1)}
        }
        app.run()
    }
    @MainActor static func run()async throws{
        let fm=FileManager.default
        let dir=URL(fileURLWithPath:"/tmp").resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let file=dir.appendingPathComponent("sample.kdbx"),socket=dir.appendingPathComponent("test.sock")
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),pw=UUID().uuidString
        let initial=try Store.run(Request(op:"create",password:pw),worker:worker)
        let site="https://login.example.org",alias="https://portal.example.net"
        let account="fixture",secret=UUID().uuidString,root=initial.groups[0].id
        var wild=Row(group:root,title:"shared",user:account,secret:"before",url:alias)
        wild.loginDomains=LoginDomains(include:["*.example.org"])
        let old=try Store.run(Request(op:"edit",password:pw,blob:initial.blob,row:wild),worker:worker)
        let original=old.blob!
        try original.write(to:file)
        let model=Library()
        model.file=file;model.touchEnabled=true;model.workerURL=worker
        model.backupDirectory=dir.appendingPathComponent("backups")
        var touches=0,canTouch=true
        model.testBrowserUnlock={_ in touches+=1;return canTouch ? pw:nil}
        model.testBrowserInFront={true}
        try LocalLink.start(socket){peer in
            guard let message=try? PipeIO.read(peer),let origin=message["origin"] else{return}
            let done=DispatchSemaphore(value:0)
            Task{@MainActor in
                defer{done.signal()}
                let submission=BrowserSubmission(message)
                guard submission != nil || message["action"]=="prepare" else{return}
                await model.handleEdge(origin,true,peer,submission:submission)
            }
            done.wait()
        }
        func request(_ name:String,_ password:String)->Msg{
            ["action":"save","origin":site,"account":name,"password":password]
        }
        func reply(_ message:Msg,confirm:String=site)->Task<Msg,Error>{
            Task.detached{
                let client=try LocalLink.link(socket)
                defer{try? client.close()}
                try PipeIO.send(message,client)
                let ready=try PipeIO.read(client)
                if ready["error"] != nil{return ready}
                if message["action"]=="save"{
                    precondition(ready==["origin":site,"status":"ready"])
                }else{
                    precondition(ready["account"]=="fresh" && ready["password"]?.count==24)
                }
                try PipeIO.send(["origin":confirm,"action":"confirm"],client)
                let answer=try PipeIO.read(client)
                precondition(answer["password"]==nil && answer["account"]==nil)
                return answer
            }
        }
        func views(_ view:NSView)->[NSView]{[view]+view.subviews.flatMap(views)}
        func prompt(_ action:String)async throws->[NSView]{
            for _ in 0..<600{
                if let panel=model.fillPanel,panel.isVisible,panel.isKeyWindow,let view=panel.contentView{
                    let items=views(view)
                    if items.compactMap({$0 as? NSButton}).contains(where:{$0.title==action}){
                        try await Task.sleep(nanoseconds:90_000_000)
                        guard model.fillPanel===panel,panel.isKeyWindow else{continue}
                        precondition(!model.opened && model.rows.isEmpty && model.password.isEmpty && panel.isKeyWindow)
                        return items
                    }
                }
                try await Task.sleep(nanoseconds:25_000_000)
            }
            throw Failure.invalid
        }
        func press(_ action:String,_ items:[NSView]){
            items.compactMap{$0 as? NSButton}.first{$0.title==action}!.performClick(nil)
        }
        func locked()async throws{
            for _ in 0..<80 where model.edgeActive{try await Task.sleep(nanoseconds:5_000_000)}
            precondition(!model.opened && !model.edgeActive && !model.savingChanges && model.fillPanel==nil)
            precondition(model.rows.isEmpty && model.password.isEmpty && model.engine==nil && model.bytes==nil && model.approvalDisk==nil)
        }
        func rows()throws->[Row]{try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker).rows}
        let data=request(account,secret)
        let wrong=try await reply(data,confirm:alias).value
        precondition(wrong["error"] != nil && touches==0)
        canTouch=false
        let no=try await reply(data).value
        precondition(no["error"] != nil && touches==1)
        canTouch=true
        let cancel=reply(data)
        let first=try await prompt("确认保存")
        press("取消",first)
        let rejected=try await cancel.value
        precondition(rejected["error"] != nil && (try? Store.read(file))==original)
        try await locked()
        print("PASS locked save requires the right confirmed origin, a fresh fingerprint and explicit consent")
        let fresh=reply(data)
        press("确认保存",try await prompt("确认保存"))
        let created=try await fresh.value
        precondition(created["status"]?.contains("已保存")==true && touches==3)
        try await locked()
        let saved=try Store.read(file),added=try rows()
        precondition(added.count==2 && added.first{$0.url==alias}?.secret=="before" && added.first{$0.url==site}?.secret==secret)
        let archive=VaultBackups(root:model.backupDirectory,file:file)
        let backup=try fm.contentsOfDirectory(at:archive.folder,includingPropertiesForKeys:nil).first!
        precondition((try? Data(contentsOf:backup))==original)
        let same=try await reply(data).value
        precondition(same==["status":"已有相同记录"] && (try? Store.read(file))==saved)
        print("PASS exact entry created separately from wildcard, previous encrypted bytes backed up, identical save does not rewrite")
        let next=request(account,secret+"-new")
        let stale=reply(next)
        let stalePanel=try await prompt("确认更新")
        try original.write(to:file,options:.atomic)
        press("确认更新",stalePanel)
        let refused=try await stale.value
        precondition(refused["error"] != nil && (try? Store.read(file))==original)
        try saved.write(to:file,options:.atomic)
        try await locked()
        let change=reply(next)
        press("确认更新",try await prompt("确认更新"))
        let updated=try await change.value
        try await locked()
        let current=try rows()
        let changed=current.first{$0.url==site}!
        precondition(updated["status"] != nil && current.count==2 && changed.secret==secret+"-new")
        precondition(changed.id==added.first{$0.url==site}!.id && changed.history>0 && current.first{$0.url==alias}?.secret=="before")
        print("PASS stale snapshot refused, exact update preserves entry ID and history and leaves the main vault locked")
        let manual=reply(["origin":site,"action":"prepare"])
        let form=try await prompt("填到当前页")
        let fields=form.compactMap{$0 as? NSTextField}.filter{$0.isEditable && !($0 is NSSecureTextField)}
        fields.first!.stringValue="fresh"
        form.compactMap{$0 as? NSButton}.first{$0.title.contains("24")}!.state = .on
        let before=touches
        press("填到当前页",form)
        let final=try await prompt("确认保存")
        precondition(touches==before+1)
        press("确认保存",final)
        let generated=try await manual.value
        try await locked()
        precondition(generated["status"] != nil && (try? rows().first{$0.user=="fresh"}?.secret.count)==24)
        print("PASS manual generation sends only new input, authenticates once after submission and saves without opening the vault")
        let unchanged=try Store.read(file)
        for reason in ["audit","lock"]{
            let edit=try LockedSave(origin:site,file:file,worker:worker,password:pw,input:BrowserSubmission(data)!)
            if reason=="audit"{edit.disk.failBeforeWrite=true}
            var n=0
            do{
                try edit.commit(0,backupDir:model.backupDirectory){
                    n+=1
                    if reason=="lock" && n==5{throw CancellationError()}
                }
                preconditionFailure("unexpected write")
            }catch{}
            do{try edit.commit(0,backupDir:model.backupDirectory){};preconditionFailure("replay")}catch{}
            edit.disk.finish()
            precondition((try? Store.read(file))==unchanged)
        }
        let log=try ApprovalDisk(file).inspect(password:pw,worker:worker)
        precondition(log.grants.isEmpty && !String(describing:log).contains(secret))
        precondition(log.events.contains{$0.action=="锁定时更新密码" && $0.outcome == .done})
        print("PASS interrupted commit, audit failure and replay do not overwrite the vault, no secrets or grants in audit")

        let duplicate=Row(group:root,title:"separate",user:account,secret:"original",url:site)
        let duplicateDB=try Store.run(Request(op:"edit",password:pw,blob:unchanged,row:duplicate),worker:worker)
        let duplicateID=duplicateDB.selected!
        try duplicateDB.blob!.write(to:file)
        let missingUser=reply(request("",secret+"-chosen"))
        let addUser=try await prompt("继续")
        addUser.compactMap{$0 as? NSTextField}.first{$0.isEditable}!.stringValue=account
        press("继续",addUser)
        // The account question and the disambiguation step both say 继续.
        for _ in 0..<500 where model.fillPanel==nil{try await Task.sleep(nanoseconds:25_000_000)}
        let choose=try await prompt("继续")
        let menu=choose.compactMap{$0 as? NSPopUpButton}.first!
        precondition(menu.numberOfItems==3 && menu.indexOfSelectedItem==0)
        menu.selectItem(at:menu.itemTitles.firstIndex{$0.contains("separate")}!)
        press("继续",choose)
        press("确认更新",try await prompt("确认更新"))
        let answered=try await missingUser.value
        try await locked()
        let selected=try rows()
        precondition(answered["status"] != nil && selected.first{$0.id==duplicateID}?.secret==secret+"-chosen")
        precondition(selected.first{$0.id==changed.id}?.secret==secret+"-new")
        print("PASS missing username collected locally, duplicate login requires selection, only chosen ID changes")
        let ref=Row(group:root,title:"link",user:"reference",secret:"{REF:P@I:"+changed.id+"}",url:site)
        let linked=try Store.run(Request(op:"edit",password:pw,blob:Store.read(file),row:ref),worker:worker)
        try linked.blob!.write(to:file)
        let linkAnswer=try await reply(request("reference",secret+"-no")).value
        try await locked()
        precondition(linkAnswer["error"] != nil && (try? Store.read(file))==linked.blob)
        let lock=reply(request("fresh",secret+"-cancel"))
        _=try await prompt("确认更新")
        model.lock()
        let lockedAnswer=try await lock.value
        try await locked()
        precondition(lockedAnswer["error"] != nil && (try? Store.read(file))==linked.blob)
        print("PASS referenced credential and screen-lock cancellation never overwrite another password")

        let binding=Data(UUID().uuidString.utf8),pin="872038",count=touches
        model.testNoSensor=false;model.touchEnabled=true;model.testLid = .external;model.refreshLid()
        model.pinSession=PINSession(try PINRecord.seal(pw,pin:pin,binding:binding,lidOnly:true),binding:binding)
        for yes in [false,true]{
            let pending=reply(request("pinuser",secret))
            let native=try await prompt("验证")
            native.compactMap{$0 as? NSSecureTextField}.first!.stringValue=pin
            press("验证",native)
            let check=try await prompt("确认保存")
            precondition((try? Store.read(file))==linked.blob && touches==count)
            press(yes ? "确认保存":"取消",check)
            let response=try await pending.value
            try await locked()
            let current=try rows()
            precondition((response["status"] != nil)==yes && current.contains(where:{$0.user=="pinuser" && $0.secret==secret})==yes)
        }
        print("PASS native PIN does not replace save consent and keeps the main vault locked")
    }
}

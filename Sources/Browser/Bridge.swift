import AppKit
import LocalAuthentication
import Security

extension Library {
    func websiteRows(_ origin:String)->[Row] {
        var exact=[Row](),wild=[Row]()
        for r in rows where BrowserPolicy.matches(r,origin){
            if BrowserPolicy.exact(r,origin){exact.append(r)}else{wild.append(r)}
        }
        return exact+wild
    }
    func popupAccounts(_ origin:String,offset:String?=nil)->Msg {
        guard replicaReady else{return ["error":syncRestriction]}
        guard !paused(.browser) else{return ["error":"授权中心已暂停 Edge 访问。"]}
        guard opened,httpsOrigin(origin)==origin else{
            return ["error":canReviewLocked ? "可用 "+authName+" 填充一次。查看列表需解锁。":"请先解锁 Cove，再刷新列表。"]
        }
        guard !busy,!stale,!quitWaiting,!savingChanges,let start=Int(offset ?? "0"),start>=0 else{return ["error":"请等待保存或刷新完成。"]}
        let matches=websiteRows(origin)
        guard start<=matches.count else{return ["error":"列表已变化，请刷新。"]}
        popupChoices.removeAll()
        let deadline=ProcessInfo.processInfo.systemUptime+30
        let list=matches.dropFirst(start).prefix(20).map{row -> Msg in
            let key=UUID().uuidString
            popupChoices[key]=(origin,row.id,deadline)
            func label(_ text:String)->String {
                let trimmed=String(decoding:text.utf8.prefix(160),as:UTF8.self)
                return trimmed.unicodeScalars.filter{!CharacterSet.controlCharacters.contains($0)}.map(String.init).joined()
            }
            return ["choice":key,"title":label(row.label),"user":label(BrowserPolicy.account(row,rows) ?? ""),
                    "match":BrowserPolicy.exact(row,origin) ? "精确":"泛域名"]
        }
        guard let data=try? JSONEncoder().encode(list) else{return ["error":"无法读取账号列表。"]}
        return ["accounts":String(decoding:data,as:UTF8.self),"total":String(matches.count)]
    }
    func locateWebsite(_ origin:String,edit:Bool,choice:String?=nil)->[String:String] {
        guard replicaReady else{return ["error":syncRestriction]}
        guard !paused(.browser) else{return ["error":"授权中心已暂停 Edge 访问。"]}
        guard httpsOrigin(origin)==origin,opened else{return ["error":"请先解锁 Cove，再重新定位。"]}
        guard !busy,!savingChanges,!selecting,!edgeActive,!stale,!quitWaiting,draft==nil,!addingGroup,
              !managingApprovals,mergeInput==nil,reviewPanel==nil,pendingNote==nil else{
            return ["error":"请先完成 Cove 中的操作，再重新定位。"]
        }
        var target:Row?
        if let choice {
            guard let grant=popupChoices.removeValue(forKey:choice),grant.origin==origin,
                  grant.deadline>ProcessInfo.processInfo.systemUptime,
                  let row=rows.first(where:{$0.id==grant.id}),BrowserPolicy.matches(row,origin)
            else{return ["error":"账号列表已变化或过期，请刷新后重试。"]}
            target=row
            popupChoices.removeAll()
        }
        filter("web")
        query=origin
        locatedOrigin=origin
        let items=filtered
        chosen=target?.id ?? items.first?.id ?? ""
        if let target {draft=target}
        else if edit && items.count==1 {draft=items[0]}
        return ["status":"located"]
    }
    func startBrowser(){
        do{
            try LocalLink.start{[weak self] handle in
                guard let query=try? PipeIO.read(handle,limit:32768),let origin=query["origin"] else{return}
                if origin=="cove-kube"{KubeTickets.shared.respond(query,handle);return}
                let signal=DispatchSemaphore(value:0)
                Task{@MainActor in
                    defer{signal.signal()}
                    guard let self else{return}
                    if origin=="cove-cli"{
                        if let command=query["action"],VaultCLI.commands.contains(command){await self.cliRequest(query,handle);return}
                        if query["action"]=="resolve",let name=query["alias"] {
                            try? PipeIO.send(self.resolveShortcut(name),handle)
                        }else{await self.useTool(query,connection:handle)}
                        return
                    }
                    if origin=="ping"{
                        let locked=self.canReviewLocked && !self.paused(.browser) ? (self.usingPIN ? "pin":"touch"):"locked"
                        let state=self.opened ? (self.busy || self.savingChanges || self.stale ? "busy":"ready"):locked
                        try? PipeIO.send(["status":"ok","backend":"KDBX","state":state],handle)
                        return
                    }
                    guard origin.count<270,httpsOrigin(origin)==origin else{return}
                    switch query["action"] {
                    case "accounts":
                        try? PipeIO.send(self.popupAccounts(origin,offset:query["offset"]),handle)
                    case "locate","edit","editAccount":
                        let choice=query["action"]=="editAccount" ? (query["choice"] ?? ""):nil
                        let reply=self.locateWebsite(origin,edit:query["action"]=="edit",choice:choice)
                        try? PipeIO.send(reply,handle)
                        NSApp.activate(ignoringOtherApps:true)
                        NSApp.windows.first{$0.canBecomeMain}?.makeKeyAndOrderFront(nil)
                    case "save":
                        guard let submission=BrowserSubmission(query) else{
                            try? PipeIO.send(["error":"请检查登录信息或手动保存。"],handle)
                            return
                        }
                        await self.handleEdge(origin,true,handle,submission:submission)
                    case "fill","prepare":await self.handleEdge(origin,query["action"]=="prepare",handle)
                    default:return
                    }
                }
                signal.wait()
            }
            bridgeOnline=true
        } catch {bridgeOnline=false}
    }
    func handleEdge(_ origin:String,_ prepare:Bool,_ handle:FileHandle,submission:BrowserSubmission?=nil)async{
        func fail(_ text:String){try? PipeIO.send(["error":text],handle)}
        guard replicaReady else{return fail(syncRestriction)}
        guard httpsOrigin(origin)==origin else{return fail("请核对 HTTPS 网址。")}
        guard opened else{
            guard !paused(.browser) else{return fail("授权中心已暂停 Edge 访问。")}
            guard browserInFront else{return fail("请回到原来的 Edge 页面重新发起。")}
            await lockedBrowser(origin,handle,prepare:prepare,submission:submission)
            return
        }
        guard !managingApprovals,!managingBackups,!showWorkspace,!duplicatesOpen,mergeInput==nil,!quitWaiting,!busy,!savingChanges,!selecting,!edgeActive,!stale,draft==nil,!addingGroup,let file,let bytes else{return fail("请在 Cove 完成编辑或刷新数据库。")}
        refreshLid()
        let token=session,revision=authRevision
        edgeActive=true
        defer{if session==token{edgeContext?.invalidate();edgeActive=false;edgeContext=nil}}
        func valid()->Bool{
            replicaReady && opened && session==token && currentAuth(revision) && edgeActive && !stale && !busy && !savingChanges &&
            !managingApprovals && !managingBackups && !showWorkspace && !duplicatesOpen &&
            mergeInput==nil && !quitWaiting && !selecting && draft==nil && !addingGroup &&
            self.bytes==bytes && self.file==file
        }
        func fresh()async->Bool{
            guard valid() else{return false}
            let same=await Task.detached{(try? Store.readForAccess(file))==bytes}.value
            if !same && session==token{if replica != nil{replicaVerified=false}else{stale=true}}
            return same && valid() && !paused(.browser)
        }
        await loadApprovals()
        guard valid(),!savingChanges else{return fail("密码库已变更。")}
        var eventRow:String?,result=AuditResult.denied,action=prepare ? "准备登录信息":"申请填充"
        defer{audit(.browser,result,action,rowID:eventRow,label:origin,source:"Microsoft Edge",token:token)}
        if paused(.browser){result = .blocked;return fail("授权中心已暂停 Edge 访问。")}
        guard browserInFront else{result = .blocked;return fail("请回到原来的 Edge 页面重新发起。")}
        let expectedDirect=prepare ? nil:FillOption.directID(FillOption.options(rows,all:rows,origin:origin))
        func auth()async->Bool{
            let action=prepare ? "创建或更新密码":(expectedDirect==nil ? "选择登录账号":"验证后直接填充登录信息")
            if offersPIN{
                do{_=try await browserPIN(origin,handle,reason:action,current:valid);return true}
                catch{return false}
            }
            let ctx=LAContext();ctx.localizedFallbackTitle="";edgeContext=ctx
            guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .touchID else{return false}
            return (try? await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,localizedReason:"Cove · "+action+" · "+origin)) == true
        }
        let changed="操作已取消或密码库已变更，请重新发起。"
        if submission != nil {
            // The document resumes its original submission only when the native
            // peer is ready. Do not prompt for a write if the form changed.
            action="取消网页保存"
            let deadline=ProcessInfo.processInfo.systemUptime+15
            do{try PipeIO.send(["origin":origin,"status":"ready"],handle)}catch{return}
            let reply=await Task.detached{try? PipeIO.read(handle)}.value
            guard ProcessInfo.processInfo.systemUptime<deadline,
                  reply?["origin"]==origin,reply?["action"]=="confirm",
                  valid(),!paused(.browser) else{return fail(changed)}
        }
        guard await auth() else{return fail(offersPIN && !usingPIN ? PINIssue.unavailable.message:authName+" 未通过或已取消。")}
        guard await fresh(),browserInFront else{return fail(changed)}
        let candidates=rows.filter{BrowserPolicy.matches($0,origin,prepare:prepare)}
        func ask(_ title:String,_ info:String,_ view:NSView?,_ action:String)async->Bool{
            guard valid(),browserInFront,!paused(.browser) else{return false}
            let ok=await browserPrompt(title,origin:origin,vault:Caller.safe(file.lastPathComponent),
                                       info:info,view:view,action:action,connection:handle)
            return ok && valid() && browserInFront && !paused(.browser)
        }
        if !prepare {
            let options=FillOption.options(candidates,all:rows,origin:origin)
            guard !options.isEmpty else{result = .blocked;action="未找到有效匹配";return fail("此库没有匹配的有效 HTTPS 登录，请核对网址或关联系统。")}
            let picked:String
            if let expectedDirect {
                guard FillOption.directID(options)==expectedDirect else{return fail(changed)}
                picked=expectedDirect
            }else{
                let selection=await pickLogin(origin,file,options,connection:handle)
                guard let selection,options.contains(where:{$0.id==selection}),await fresh() else{return fail(changed)}
                picked=selection
            }
            guard browserInFront,LocalLink.waiting(handle),let row=rows.first(where:{$0.id==picked}),candidates.contains(row),
                  BrowserPolicy.matches(row,origin),expectedDirect==nil || BrowserPolicy.exact(row,origin),
                  let s=BrowserPolicy.source(row,rows),!s.secret.isEmpty,let user=BrowserPolicy.account(row,rows) else{return fail(changed)}
            eventRow=row.id
            action=BrowserPolicy.exact(row,origin) ? "精确匹配 · 交付登录信息":"泛域名 · 交付登录信息"
            do{try PipeIO.send(["origin":origin,"account":user,"password":s.secret],handle);result = .done;recordUse(row.id)}
            catch{result = .failed}
            return
        }
        guard let input=await browserInput(origin,submission:submission,ask:ask) else{return fail(changed)}
        let user=input.account,secret=input.password
        if submission==nil {
            guard await fresh() else{return fail(changed)}
            do {try PipeIO.send(["origin":origin,"account":user,"password":secret],handle)}catch{result = .failed;return}
            audit(.browser,.done,"交付待保存的登录信息",label:origin,source:"Microsoft Edge",token:token)
            action="未确认保存"
            let done=await Task.detached{try? PipeIO.read(handle)}.value
            guard done?["action"]=="confirm",done?["origin"]==origin,edgeActive,valid() else{return fail(changed)}
            guard await fresh() else{return fail(changed)}
        }
        let matches=BrowserSubmission.matches(rows,origin:origin,account:user)
        var update=Row(group:groups.first?.id ?? "",title:URL(string:origin)?.host ?? origin,user:user,secret:secret,url:origin)
        if !matches.isEmpty {
            let menu=BrowserSubmission.menu(matches,all:rows)
            if matches.count>1{
                guard await ask("选择要更新的条目","多个登录具有相同账号。",menu,"继续") else{return fail(changed)}
            }
            guard matches.indices.contains(menu.indexOfSelectedItem) else{return fail(changed)}
            let target=matches[menu.indexOfSelectedItem]
            guard let source=BrowserPolicy.source(target,rows) else{return fail("引用无效或已过期，请在 Cove 手动编辑。")}
            if submission != nil && source.id != target.id {
                result = .blocked
                return fail("此条目引用了其他账号，请在 Cove 中核对并手动更新。")
            }
            eventRow=source.id
            if source.secret.utf8.elementsEqual(secret.utf8){result = .done;action="已有相同记录";try? PipeIO.send(["status":"已有相同记录"],handle);return}
            update=source;update.secret=secret
        }
        let shared=update.linked || (!update.id.isEmpty && rows.contains{!$0.bin && $0.ref==update.id})
        let prompt="账号 · "+Caller.safe(user)+"\n条目 · "+Caller.safe(update.label)+"\n请确认网站已接受新密码。"+(shared ? "\n此密码被多个系统共用，保存后会一并更新。":"")
        guard await ask(matches.isEmpty ? "保存到 KDBX？":"更新 KDBX 密码？",prompt,nil,"确认保存"),await fresh() else{return fail(changed)}
        let saved=await withCheckedContinuation{continuation in
            perform("edit",row:update){success in continuation.resume(returning:success)}
        }
        action=matches.isEmpty ? "保存登录":"更新密码";result=saved ? .done:.failed
        if saved {try? PipeIO.send(["status":"已保存到 Cove · KDBX"],handle)}
        else {fail("未能保存，请检查 Cove 中的提示。")}
    }
}

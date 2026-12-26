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
        guard !paused(.browser) else{return ["error":"授权中心已暂停 Edge 访问。"]}
        guard opened,httpsOrigin(origin)==origin else{return ["error":"请先解锁 Cove，再刷新列表。"]}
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
                        try? PipeIO.send(["status":"ok","backend":"KDBX","state":self.opened ? self.busy || self.savingChanges || self.stale ? "busy":"ready":"locked"],handle)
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
        guard opened else{
            NSApp.activate(ignoringOtherApps:true)
            NSApp.windows.first{$0.canBecomeMain}?.makeKeyAndOrderFront(nil)
            return fail("请先解锁 Cove，再重试。")
        }
        guard !managingApprovals,!managingBackups,!showWorkspace,!duplicatesOpen,mergeInput==nil,!quitWaiting,httpsOrigin(origin)==origin,!busy,!savingChanges,!selecting,!edgeActive,!stale,draft==nil,!addingGroup,let file,let bytes else{return fail("请在 Cove 完成编辑或刷新数据库。")}
        let token=session
        edgeActive=true
        defer{if session==token{edgeActive=false;edgeDialog=nil;edgeContext=nil}}
        func valid()->Bool{
            opened && session==token && edgeActive && !stale && !busy && !savingChanges &&
            !managingApprovals && !managingBackups && !showWorkspace && !duplicatesOpen &&
            mergeInput==nil && !quitWaiting && !selecting && draft==nil && !addingGroup &&
            self.bytes==bytes && self.file==file
        }
        func fresh()async->Bool{
            guard valid() else{return false}
            let same=await Task.detached{(try? Store.read(file))==bytes}.value
            if !same && session==token{stale=true}
            return same && valid() && !paused(.browser)
        }
        await loadApprovals()
        guard valid(),!savingChanges else{return fail("密码库已变更。")}
        var eventRow:String?,result=AuditResult.denied,action=prepare ? "准备登录信息":"申请填充"
        defer{audit(.browser,result,action,rowID:eventRow,label:origin,source:"Microsoft Edge",token:token)}
        if paused(.browser){result = .blocked;return fail("授权中心已暂停 Edge 访问。")}
        let expectedDirect=prepare ? nil:FillOption.directID(FillOption.options(rows,all:rows,origin:origin))
        func auth()async->Bool{
            let ctx=LAContext();ctx.localizedFallbackTitle="";edgeContext=ctx
            guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .touchID else{return false}
            let action=prepare ? "创建或更新密码":(expectedDirect==nil ? "选择登录账号":"验证后直接填充登录信息")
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
        guard await auth() else{return fail("Touch ID 未通过或已取消。")}
        guard await fresh() else{return fail(changed)}
        let candidates=rows.filter{BrowserPolicy.matches($0,origin,prepare:prepare)}
        func ask(_ title:String,_ info:String,_ view:NSView?,_ action:String)->Bool{
            guard valid() else{return false}
            let alert=NSAlert()
            alert.messageText=title
            alert.informativeText=origin+"\n"+file.lastPathComponent+"\n\n"+info
            alert.accessoryView=view
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:action)
            alert.window.sharingType = .none
            edgeDialog=alert
            NSApp.activate(ignoringOtherApps:true)
            let ok=alert.runModal() == .alertSecondButtonReturn
            edgeDialog=nil
            return ok && valid()
        }
        func chooser(_ list:[Row])->NSPopUpButton{
            let menu=NSPopUpButton(frame:.init(x:0,y:0,width:360,height:28))
            for (j,r) in list.enumerated(){
                let badge=BrowserPolicy.exact(r,origin) ? "":("泛域名 · "+(r.loginDomains?.match(String(origin.dropFirst(8))) ?? "")+" · ")
                let display=badge+Caller.safe(BrowserPolicy.account(r,rows) ?? "")+" · "+Caller.safe(r.label)
                menu.addItem(withTitle:"\(j+1). "+display.replacingOccurrences(of:"\n",with:" "))
            }
            return menu
        }
        if !prepare {
            let options=FillOption.options(candidates,all:rows,origin:origin)
            guard !options.isEmpty else{result = .blocked;action="未找到有效匹配";return fail("此库没有匹配的有效 HTTPS 登录，请核对网址或关联系统。")}
            let picked:String
            if let expectedDirect {
                guard FillOption.directID(options)==expectedDirect else{return fail(changed)}
                picked=expectedDirect
            }else{
                let picker=FillPanel(contentRect:.zero,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
                fillPanel=picker
                let selection=picker.present(origin:origin,vault:Caller.safe(file.lastPathComponent),options:options)
                if fillPanel===picker{fillPanel=nil}
                guard let selection,options.contains(where:{$0.id==selection}),await fresh() else{return fail(changed)}
                picked=selection
            }
            guard let row=rows.first(where:{$0.id==picked}),candidates.contains(row),
                  BrowserPolicy.matches(row,origin),expectedDirect==nil || BrowserPolicy.exact(row,origin),
                  let s=BrowserPolicy.source(row,rows),!s.secret.isEmpty,let user=BrowserPolicy.account(row,rows) else{return fail(changed)}
            eventRow=row.id
            action=BrowserPolicy.exact(row,origin) ? "精确匹配 · 交付登录信息":"泛域名 · 交付登录信息"
            do{try PipeIO.send(["origin":origin,"account":user,"password":s.secret],handle);result = .done;recordUse(row.id)}
            catch{result = .failed}
            return
        }
        let user: String
        let secret: String
        if let submission {
            secret=submission.password
            if submission.account.isEmpty {
                let field=NSTextField(frame:.init(x:0,y:0,width:350,height:26))
                field.placeholderString="账号或邮箱"
                guard ask("补充登录账号","网页没有明确的账号框。请填写本次登录的账号。",field,"继续") else{return fail(changed)}
                user=field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            }else{
                user=submission.account
            }
            guard BrowserSubmission.validAccount(user) else{return fail("请输入有效的登录账号。")}
        }else{
            let panel=NSView(frame:.init(x:0,y:0,width:360,height:112))
            let name=NSTextField(frame:.init(x:0,y:78,width:360,height:26))
            name.placeholderString="账号或邮箱"
            let pw=NSSecureTextField(frame:.init(x:0,y:42,width:360,height:26))
            pw.placeholderString="新密码"
            let generate=NSButton(checkboxWithTitle:"生成 24 位随机密码",target:nil,action:nil)
            generate.frame = .init(x:0,y:4,width:350,height:30)
            for v in [name,pw,generate] as [NSView]{panel.addSubview(v)}
            guard ask("为网站准备登录信息","只填入当前网页。提交后请再次确认保存。",panel,"填到当前页") else{return fail(changed)}
            user=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            let chars=Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%+-_")
            secret=generate.state == .on ? String((0..<24).map{_ in chars.randomElement()!}):pw.stringValue
            pw.stringValue=""
            guard !user.isEmpty,!secret.isEmpty,user.utf8.count<=512,secret.utf8.count<=4096 else{return fail("请填写有效的账号和密码。")}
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
            let menu=chooser(matches)
            if matches.count>1 && !ask("选择要更新的条目","多个登录具有相同账号。",menu,"继续"){return fail(changed)}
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
        guard ask(matches.isEmpty ? "保存到 KDBX？":"更新 KDBX 密码？",prompt,nil,"确认保存"),await fresh() else{return fail(changed)}
        let saved=await withCheckedContinuation{continuation in
            perform("edit",row:update){success in continuation.resume(returning:success)}
        }
        action=matches.isEmpty ? "保存登录":"更新密码";result=saved ? .done:.failed
        if saved {try? PipeIO.send(["status":"已保存到 Cove · KDBX"],handle)}
        else {fail("未能保存，请检查 Cove 中的提示。")}
    }
}

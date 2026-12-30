import AppKit

enum VaultCLI {
    static let commands=["ls","tree","status","auth","cp","doctor","search","create","kube-import"]
    static let copyUsage="""
    cove cp [-rn] [--dry-run] <本地路径> cove://包名[/路径]
    cove cp [-rn] [--dry-run] cove://包名[/路径] <本地路径>
      -r  递归复制目录内容     -n  跳过已有文件
      --dry-run  仅预览计划   --  结束选项
    """
    static func usage(_ name:String)->String{
        switch name{
        case "kube-import":return "cove kubectl import <配置文件>    在 Cove 中核对后导入"
        case "create":return EntryRequest.help
        case "cp":return copyUsage
        case "auth":return "cove auth list\ncove auth revoke <授权 UUID>\ncove auth revoke --temporary"
        case "doctor":return "cove doctor  检查连接、同步、授权与程序绑定"
        case "search":return "cove search <关键词…>  只列出类型、标题与短 ID，勿输入密钥"
        case "status":return "cove status"
        default:return "cove \(name) [cove://包名或@ID[/目录]]"
        }
    }
    static func query(_ command:String,_ args:[String])throws->Msg {
        var q=["origin":"cove-cli","action":command]
        switch command{
        case "kube-import":
            guard args.count==1,!args[0].isEmpty,Caller.safe(args[0])==args[0] else{throw Failure.invalid}
            q["file"]=URL(fileURLWithPath:args[0]).standardizedFileURL.path
        case "create":return try EntryRequest.query(args)
        case "ls","tree":
            guard args.isEmpty || (args.count==1 && args[0].hasPrefix("cove://")) else{throw PackageError.path}
            q["path"]=args.first ?? "cove://"
        case "status","doctor":guard args.isEmpty else{throw PackageError.path}
        case "search":
            let query=args.joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            guard !query.isEmpty,query.utf8.count<=512 else{throw PackageError.path}
            q["query"]=query
        case "auth":
            if args==["list"]{q["op"]="list"}
            else if args==["revoke","--temporary"]{q["op"]="temporary"}
            else if args.count==2,args[0]=="revoke",let id=UUID(uuidString:args[1]){
                q["op"]="revoke";q["id"]=id.uuidString
            }else{throw PackageError.path}
        case "cp":
            var operands=[String](),flags=true
            for arg in args {
                if flags && arg=="--"{flags=false;continue}
                if flags && arg=="--dry-run"{q["preview"]="yes";continue}
                if flags && arg.hasPrefix("-"){
                    guard arg.count>1,arg.dropFirst().allSatisfy({"rn".contains($0)}) else{throw PackageError.path}
                    if arg.contains("r"){q["recursive"]="yes"}
                    if arg.contains("n"){q["skip"]="yes"}
                    continue
                }
                guard !arg.isEmpty else{throw PackageError.path}
                operands.append(arg.hasPrefix("cove://") ? arg:URL(fileURLWithPath:arg).standardizedFileURL.path)
            }
            guard operands.count==2 else{throw PackageError.path}
            _=try PackageCopy(operands[0],operands[1])
            q["source"]=operands[0];q["target"]=operands[1]
        default:throw PackageError.path
        }
        return q
    }
    static func run(_ name:String,_ args:[String],_ socket:URL)->Never{
        if args==["--help"]{print(usage(name));exit(0)}
        guard let q=try? query(name,args) else{print(usage(name));exit(2)}
        do{
            let h=try LocalLink.link(socket)
            try PipeIO.send(q,h)
            var response=try Tools.reviewedReply(h)
            while let chunk=response["chunk"]{
                try FileHandle.standardOutput.write(contentsOf:Data(chunk.utf8))
                response=try PipeIO.read(h,limit:65536)
            }
            if let status=response["status"]{if !status.isEmpty{print(status)};exit(0)}
            FileHandle.standardError.write(Data(((response["error"] ?? "操作失败")+"\n").utf8))
        }catch{FileHandle.standardError.write(Data("无法连接 Cove，请检查 Mac 客户端是否运行。\n".utf8))}
        exit(1)
    }
    // Keep each frame small even for a large package. Do not block AppKit on stdout.
    static func reply(_ text:String,_ h:FileHandle)async throws{
        try await Task.detached{
            var part=""
            for scalar in text.unicodeScalars{
                if part.utf8.count>=8192{try PipeIO.send(["chunk":part],h);part=""}
                part.unicodeScalars.append(scalar)
            }
            try PipeIO.send(["status":part],h)
        }.value
    }
}

struct PackageIndex {
    let dirs:Set<String>
    let paths:[String:FileInfo]
    let children:[String:[String]]
    let orderedNames:[String]
    static func parent(_ path:String)->String{path.lastIndex(of:"/").map{String(path[..<$0])} ?? ""}
    static func leaf(_ path:String)->String{String(path.split(separator:"/").last ?? "")}
    static func join(_ folder:String,_ child:String)->String{folder.isEmpty ? child:folder+"/"+child}
    init(_ row:Row){
        var folders=Set(row.directories ?? []),entries=[String:FileInfo]()
        for f in row.attachments ?? []{entries[f.name]=f}
        for path in Array(folders)+Array(entries.keys){
            var p=Self.parent(path)
            while !p.isEmpty{folders.insert(p);p=Self.parent(p)}
        }
        dirs=folders;paths=entries
        let names=folders.sorted{$0.localizedStandardCompare($1) == .orderedAscending}+entries.keys.sorted{$0.localizedStandardCompare($1) == .orderedAscending}
        orderedNames=names
        children=Dictionary(grouping:names,by:Self.parent)
    }
    func listing(_ path:String,tree:Bool)throws->[String]{
        if let f=paths[path]{return [Caller.safe(f.name)+"  \(f.size) B"]}
        guard path.isEmpty || dirs.contains(path) else{throw PackageError.missing}
        var lines=[String]()
        func append(_ folder:String,_ indent:String){
            let names=children[folder] ?? []
            for (i,name) in names.enumerated(){
                let last=i+1==names.count
                let label=Caller.safe(Self.leaf(name))+(paths[name].map{"  \($0.size) B"} ?? "/")
                lines.append((tree ? indent+(last ? "└── ":"├── "):"")+label)
                if tree && dirs.contains(name){append(name,indent+(last ? "    ":"│   "))}
            }
        }
        append(path,"")
        return lines
    }
}

extension Library {
    func cliRequest(_ q:Msg,_ h:FileHandle)async{
        let command=q["action"] ?? ""
        if command=="search" || command=="doctor"{await developerRequest(q,h);return}
        if command=="kube-import",let path=q["file"],path.hasPrefix("/"),Caller.safe(path)==path{
            await reviewKubeImport(source:URL(fileURLWithPath:path),connection:h);return
        }
        if command=="create"{
            guard let caller=Caller(h),LocalLink.waiting(h) else{return}
            do{try PipeIO.send(["status":try requestEditor(q,caller:caller)],h)}
            catch{try? PipeIO.send(["error":"无法新建，请核对参数、密码库、命令行暂停设置及是否正在编辑。"],h)}
            return
        }
        if command=="status"{
            let saving=savingChanges || pendingNote != nil || mergeWriting
            let state=opened ? "已解锁":"已锁定"
            let saved=saving ? "保存中 · "+String(pendingWrites)+" 项":!opened ? "—":stale || hasCloudConflict ? "需处理同步变化":!failedEdits.isEmpty || !pendingItems.isEmpty || recoveryURL != nil ? "请检查恢复副本或未保存的编辑":busy ? "处理中":draft != nil ? "正在编辑":"无待保存更改"
            let sync=opened ? cloud:((file.flatMap(VaultReplica.forFile)?.hasPending==true) ? (sendingCiphertext ? "正在同步本机密文":encryptedUpload != nil ? "本机已保存 · 等待 iCloud":"本机有待同步更改 · 解锁后继续"):"锁定时暂停检查")
            try? PipeIO.send(["status":"密码库  \(state)\n保存    \(saved)\n同步    "+sync],h)
            return
        }
        if ["ls","tree","cp"].contains(command),!replicaReady{
            try? PipeIO.send(["error":syncRestriction],h);return
        }
        if command=="cp"{await copyPackage(q,h);return}
        do{
            guard packageReady,!managingBackups,NSApp?.modalWindow==nil,NSApp?.mainWindow?.attachedSheet==nil,
                  let caller=Caller(h),let snapshot=bytes else{throw PackageError.busy}
            let token=session
            func validate()throws{
                guard token==session,packageReady,!managingBackups,bytes==snapshot,Caller(h)==caller else{throw PackageError.denied}
            }
            var lines=[String]()
            switch command {
            case "ls","tree":
                let tree=command=="tree",path=q["path"] ?? ""
                if path=="cove://" {
                    let packages=rows.filter{$0.isFile && !$0.bin}.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending}
                    for row in packages {
                        let suffix=row.isolated==true ? "  [已隔离]":row.guarded==true ? "  ["+authName+"]":""
                        lines.append(Caller.safe(row.title)+"  cove://@"+row.id+suffix)
                        if tree && suffix.isEmpty{lines += try PackageIndex(row).listing("",tree:true)}
                    }
                }else{
                    let op=try PackageCopy(path,"/")
                    guard let row=try op.find(rows) else{throw PackageError.missing}
                    try await authorizeListing(row,h)
                    try validate()
                    if tree{lines.append(Caller.safe(path))}
                    lines += try PackageIndex(row).listing(op.member,tree:tree)
                }
            case "auth":
                await loadApprovals()
                try validate()
                guard approvalsLoaded,approvalError.isEmpty,!loadingApprovals else{
                    try PipeIO.send(["error":approvalError.isEmpty ? "授权记录加载中，请稍后重试。":approvalError],h);return
                }
                if q["op"]=="list"{
                    let format=ISO8601DateFormatter()
                    for grant in approvals.active{
                        lines.append([grant.id.uuidString,Caller.safe(grant.alias),grant.scope.rawValue,format.string(from:grant.when)+(grant.expires.map{"  到期 "+format.string(from:$0)} ?? "")].joined(separator:"  "))
                    }
                    if lines.isEmpty{lines.append("暂无已记住的授权")}
                }else if q["op"]=="temporary"{
                    let count=revoke(temporaryOnly:true,source:caller.auditSource)
                    guard approvalError.isEmpty else{try PipeIO.send(["error":approvalError],h);return}
                    lines.append("已撤销 \(count) 条临时命令授权")
                }else if q["op"]=="revoke",let raw=q["id"],let id=UUID(uuidString:raw),
                         let grant=approvals.active.first(where:{$0.id==id}){
                    guard revoke(id:id,source:caller.auditSource)==1 else{
                        try PipeIO.send(["error":approvalError.isEmpty ? "撤销未能确认。":approvalError],h);return
                    }
                    guard approvalError.isEmpty else{try PipeIO.send(["error":approvalError],h);return}
                    lines.append("已撤销 "+Caller.safe(grant.alias)+"  "+id.uuidString)
                }else{try PipeIO.send(["error":"未找到该授权，请用 cove auth list 核对完整 ID。"],h);return}
            default:throw PackageError.path
            }
            try await VaultCLI.reply(lines.joined(separator:"\n"),h)
        }catch{try? PipeIO.send(["error":packageError(error)],h)}
    }
    func authorizeListing(_ row:Row,_ peer:FileHandle)async throws{
        guard row.guarded==true else{return}
        guard let caller=Caller(peer) else{throw PackageError.denied}
        let token=session
        await loadApprovals()
        guard token==session,packageReady,rows.contains(row),Caller(peer)==caller else{throw PackageError.denied}
        var outcome=AuditResult.denied
        defer{audit(.files,outcome,"查看受保护路径",rowID:row.id,source:caller.auditSource,token:token)}
        try await approveCopy("向终端显示受保护的文件路径",details:caller.description+"\n文件包  "+Caller.safe(row.title),peer:peer)
        outcome = .allowed
    }
}

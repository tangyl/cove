import AppKit

/// This is a request to show an editor, never a serialized Row. Recheck the
/// same allowlist on the app side, including keys added outside the CLI parser.
struct EntryRequest {
    static let help="""
    cove create api-key [--title 标题] [--template 模板] [--env 变量名] [--alias 别名] [--program 程序名]
    cove create ssh-key [--title 标题] [--alias 别名]
      模板  single、custom、github、gitlab、aliyun、aws、tencent、huawei、oauth
      single 和 custom 可以多次指定 --env，只填写变量名。授权默认关闭。
      仅请求打开新建窗口。请在 Cove 填写密钥并保存，切勿将秘密放入命令。
    """
    static let providers=["single":"单密钥","custom":"自定义","github":"GitHub","gitlab":"GitLab","aliyun":"阿里云","aws":"AWS","tencent":"腾讯云","huawei":"华为云","oauth":"OAuth"]
    let id=UUID()
    let kind:String,title:String,provider:String,names:[String],alias:String?,program:String?
    private static let options=["--title","--template","--env","--alias","--program"]
    static func query(_ args:[String])throws->Msg{
        guard let kind=args.first,args.count<=41,args.count%2==1 else{throw PackageError.path}
        var q=["origin":"cove-cli","action":"create","kind":kind]
        var names=[String]()
        for i in stride(from:1,to:args.count,by:2){
            let flag=args[i],key=String(flag.dropFirst(2)),value=args[i+1]
            guard options.contains(flag),!value.isEmpty,!value.hasPrefix("-"),q[key]==nil else{throw PackageError.path}
            if flag=="--env"{
                guard !value.contains(",") else{throw PackageError.path}
                names.append(value)
            }else{q[key]=value}
        }
        if !names.isEmpty{q["env"]=names.joined(separator:",")}
        _=try EntryRequest(q)
        return q
    }
    init(_ q:Msg)throws{
        let allowed:Set<String>=["action","origin","kind","title","template","env","alias","program"]
        guard q["origin"]=="cove-cli",q["action"]=="create",Set(q.keys).isSubset(of:allowed),
              let type=q["kind"],["api-key","ssh-key"].contains(type),
              q.values.allSatisfy({!$0.isEmpty && $0.utf8.count<=2048 && Caller.safe($0)==$0 && !$0.hasPrefix("-") && !$0.contains("=") && !$0.uppercased().contains("{REF:")}) else{throw PackageError.path}
        kind=type=="api-key" ? "API Key":"SSH 密钥"
        title=q["title"] ?? ""
        alias=q["alias"];program=q["program"]
        let template=q["template"] ?? "single"
        provider=Self.providers[template.lowercased()] ?? template
        names=q["env"]?.split(separator:",",omittingEmptySubsequences:false).map(String.init) ?? []
        guard title.utf8.count<=160,title==title.trimmingCharacters(in:.whitespacesAndNewlines),
              Credential.providers.contains(provider),alias.map({ToolRule.directAlias($0)}) ?? true,
              program.map({$0.range(of:"^[A-Za-z0-9_][A-Za-z0-9_.+-]{0,63}$",options:.regularExpression) != nil}) ?? true,
              type=="api-key" || (q["template"]==nil && q["env"]==nil && program==nil),
              names.isEmpty || provider=="单密钥" || provider=="自定义",
              names.count<=16,Set(names).count==names.count,
              names.allSatisfy({CredentialField(name:$0).validForCLI}),
              provider != "单密钥" || names.first.map({!CredentialField(name:$0).settingName}) ?? true,
              names.isEmpty || names.contains(where:{!CredentialField(name:$0).settingName}) else{throw PackageError.path}
        if let git=GitService(rawValue:provider),let program,program != git.command{throw PackageError.path}
    }
    func blankRow(group:String)->Row{
        var row=Row(group:group,title:title,kind:kind)
        if kind=="API Key"{
            var config=Credential(provider:provider)
            if let git=config.git{config.fields=git.template}
            else if config.single || config.custom {
                if config.single{row.user=names.first ?? ""}
                config.fields=names.dropFirst(config.single ? 1:0).map{n in
                    var field=CredentialField(name:n)
                    if field.settingName{field.configuration=true}
                    return field
                }
                if config.custom && config.fields.isEmpty{config.fields=[CredentialField()]}
            }
            row.credential=config
        }
        return row
    }
    // Suggestions enter the editable rule only after a deliberate toggle.
    func suggestion(for template:String)->ToolRule?{
        guard template==provider,alias != nil || program != nil else{return nil}
        var rule=GitService(rawValue:template)?.rule ?? ToolRule()
        if let alias{rule.alias=alias}
        if let program{rule.program=program}
        else if template=="阿里云"{rule.automaticAliyun=true;rule.allowExec=true}
        return rule
    }
}

extension Library {
    func requestEditor(_ q:Msg,caller:Caller)throws->String{
        let request=try EntryRequest(q)
        guard let file,let present=showMainForEntry,!busy,!savingChanges,!quitWaiting,!creating,
              !paused(.command),!edgeActive,reviewPanel==nil,vaultContext==nil,creation==nil,draft==nil,
              !mergeWriting,!managingBackups,!managingApprovals,!showWorkspace,!duplicatesOpen,
              !batchOpen,!addingGroup,NSApp?.modalWindow==nil,NSApp?.mainWindow?.attachedSheet==nil,
              !opened || packageReady else{throw PackageError.busy}
        creation=request
        creationFile=file
        creationSource=Caller.safe(caller.chain.first?.summary ?? caller.peer.summary)
        quickOnUnlock=false
        dismissQuick?()
        let locked = !opened
        if locked {
            windowPresented()
            Task{[weak self] in
                try? await Task.sleep(for:.seconds(120))
                if let self,!self.opened,self.creation?.id==request.id{self.resetCreation()}
            }
        }else{try presentCreation()}
        present()
        return locked ? "已请求新建，请在两分钟内解锁 Cove 并填写。尚未保存。":"已打开 Cove 新建窗口，请在窗口内填写并保存。"
    }
    func resetCreation(){
        if creation != nil && !opened{pendingWindowUnlock=false}
        creation=nil;creationSource="";creationFile=nil
    }
    func presentCreation()throws{
        guard let request=creation else{return}
        guard packageReady,!paused(.command),file==creationFile,let group=groups.first?.id,!managingBackups,
              !duplicatesOpen,!showWorkspace,reviewPanel==nil else{resetCreation();throw PackageError.busy}
        problem=""
        draft=request.blankRow(group:group)
    }
}

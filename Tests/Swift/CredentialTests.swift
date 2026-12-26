import Foundation
@main struct CredentialTests{
    @MainActor static func main()async throws{
        setbuf(stdout,nil);umask(0o077);signal(SIGPIPE,SIG_IGN)
        let fm=FileManager.default,dir=URL(fileURLWithPath:"/tmp/cred-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),pw=UUID().uuidString
        let vault=dir.appendingPathComponent("test.kdbx"),program=dir.appendingPathComponent("check")
        try """
        #!/bin/sh
        if [ "$GLAB_TOKEN" = demo-secret ]; then
          [ "$GLAB_HOST" = git.example.org ] && [ -z "$HOME" ]
          exit $?
        fi
        [ "$ALIBABA_CLOUD_ACCESS_KEY_ID" = demo-identifier ] &&
        [ "$ALIBABA_CLOUD_ACCESS_KEY_SECRET" = demo-secret ] &&
        [ "$ALIBABA_CLOUD_SECURITY_TOKEN" = demo-token ] &&
        [ "$ALIBABA_CLOUD_REGION_ID" = cn-hangzhou ] &&
        [ -z "$HOME" ] && [ "$#" = 0 ]
        """.write(to:program,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:program.path)
        let rule=ToolRule(alias:"demo",project:dir.path,program:program.path,digest:try ToolRule.checksum(program.path))
        let original=try Store.run(Request(op:"create",password:pw),worker:worker)
        try original.blob!.write(to:vault)
        let m=Library()
        m.file=vault;m.opened=true;m.password=pw;m.bytes=original.blob;m.groups=original.groups;m.workerURL=worker;m.backupDirectory=dir.appendingPathComponent("backups")
        let now=Int(Date().timeIntervalSince1970)
        let group=original.groups[0].id
        @MainActor func wait()async throws{
            for _ in 0..<1200{
                if !m.savingChanges && !m.checking{precondition(m.problem.isEmpty,m.problem);return}
                try await Task.sleep(for:.milliseconds(25))
            }
            fatalError("timeout")
        }
        var expected=[String:Credential]()
        for provider in Credential.providers{
            var c=Credential(provider:provider,environment:"测试环境",account:"demo",expires:now+7200,rotate:now+3600)
            var row=Row(group:group,title:provider,secret:"demo-secret",kind:"API Key")
            if c.cloud{c.token="demo-token";c.region="cn-hangzhou"}
            if c.pair{c.identifier="demo-identifier"}
            if c.single{
                row.user="GLAB_TOKEN"
                c.fields=[CredentialField(name:"GLAB_HOST",value:"git.example.org",configuration:true)]
            }
            if let git=c.git{row.secret="";c.fields=git.template;c.fields[0].value="demo-secret"}else if c.custom{row.secret="";c.fields=[.init(name:"CLIENT_ID",value:"demo-identifier"),.init(name:"CLIENT_SECRET",value:"demo-secret"),.init(name:"SERVICE_REGION",value:"east",configuration:true),.init(name:"SERVICE_HOST",value:"app.example.org",configuration:true)]}
            if provider=="阿里云"{row.tool=rule}
            row.credential=c;expected[provider]=c
            precondition(c.issue(row,forRun:true)==nil)
            precondition(!row.search.contains("demo-secret") && !row.search.contains("demo-token") && !row.search.contains("demo-identifier"))
            precondition(!BrowserPolicy.matches(row,"https://example.org") && row.credentialWarning != nil)
            m.perform("edit",row:row)
            precondition(m.problem.isEmpty,m.problem)
        }
        try await wait()
        m.filter("due");precondition(m.visible.count==Credential.providers.count)
        let opened=try Store.run(Request(op:"open",password:pw,blob:Store.read(vault)),worker:worker)
        precondition(opened.rows.count==Credential.providers.count && opened.rows.allSatisfy{$0.credential==expected[$0.title]})
        print("PASS all templates persisted, reminders, search privacy, excluded from Edge")
        for service in GitService.allCases {
            var item=opened.rows.first{$0.api.git==service}!
            let binding=try service.rule.bindingProgram(service.command)
            item.tool=binding
            var execRow=item
            let active=try binding.resolved(dir.path)
            execRow.tool=active
            let grant=try ExecGrant(ExecCommand(alias:service.command,argv:[service.command,"--version"]),execRow,active,cwd:dir.path)
            precondition(grant.environment[service.tokenKey(service.defaultHost)]=="demo-secret" && grant.environment[service.hostKey]==service.defaultHost)
            let ordinary=[service.command,"api","--hostname",service.defaultHost,"user","-X","GET"]
            let forwarded=try ExecGrant(ExecCommand(alias:service.command,argv:ordinary),execRow,active,cwd:dir.path)
            precondition(forwarded.arguments==ordinary)
            for arguments in [["auth","status","-t"],["auth","token"],["auth","git-credential","get"],["api","user","--hostname","other.invalid"]]{
                let command=ExecCommand(alias:service.command,argv:[service.command]+arguments)
                precondition(command.issue(execRow,active) != nil)
                precondition((try? ExecGrant(command,execRow,active,cwd:dir.path))==nil)
            }
            precondition(item.api.onlySecret?.value=="demo-secret")
            item.credential?.provider="自定义"
            precondition(item.api.recognizedGit==service)
        }
        precondition(GitService.github.tokenKey("team.ghe.com")=="GH_TOKEN" && GitService.github.tokenKey("github.example.org")=="GH_ENTERPRISE_TOKEN")
        for host in ["foo.com/x","*.example.com","https://example.com","token@example.org","foo.com:443"]{precondition(!GitService.validHost(host))}
        print("PASS glab and gh templates, signed local binaries, environment, legacy recognition and enterprise host")
        var mixed=opened.rows.first{$0.title=="单密钥"}!
        mixed.tool=rule;let ran=try Tools.launch(mixed,rule,agent:nil,cwd:dir.path)
        precondition(ran)
        var execRule=rule;execRule.allowExec=true;mixed.tool=execRule
        let grant=try ExecGrant(ExecCommand(alias:rule.alias,argv:[program.path]),mixed,execRule,cwd:dir.path)
        precondition(grant.environment["GLAB_TOKEN"]=="demo-secret" && grant.environment["GLAB_HOST"]=="git.example.org")
        precondition(mixed.api.items(mixed).map{$0.review}==["GLAB_TOKEN","GLAB_HOST = git.example.org"])
        let originalID=try ApprovalEntry.identity(mixed)
        mixed.credential?.fields[0].value="different.example.org"
        let changedID=try ApprovalEntry.identity(mixed)
        precondition(originalID != changedID)
        mixed.credential?.fields[0].configuration=nil
        precondition(mixed.api.issue(mixed,forRun:true)==nil && mixed.api.fields[0].review=="GLAB_HOST")
        var legacy=opened.rows.first{$0.title=="自定义"}!
        legacy.credential?.fields=[.init(name:"GLAB_TOKEN",value:"demo-secret"),.init(name:"GLAB_HOST",value:"git.example.org")]
        precondition(legacy.api.issue(legacy,forRun:true)==nil && legacy.api.items(legacy).map{$0.review}==["GLAB_TOKEN","GLAB_HOST"])
        precondition(legacy.api.onlySecret==nil)
        var one=legacy.api;one.fields[1].configuration=true
        precondition(one.onlySecret?.value=="demo-secret" && one.onlySecret?.name=="GLAB_TOKEN")
        legacy.tool=rule
        let legacyRan=try Tools.launch(legacy,rule,agent:nil,cwd:dir.path)
        precondition(legacyRan)
        print("PASS legacy custom host works while staying masked")
        mixed.credential?.fields[0].configuration=true
        mixed.user="GITLAB_TOKEN";mixed.credential?.fields[0].name="GITLAB_HOST"
        precondition(mixed.api.issue(mixed,forRun:true)==nil)
        for invalid in ["GITLAB_TOKEN","PATH","LD_TEST_HOST","A_HOST\n","SERVICE_SECRET"]{
            mixed.credential?.fields[0].name=invalid
            precondition(mixed.api.issue(mixed,forRun:true) != nil)
        }
        print("PASS scoped token and host, exec, protected defaults, review, changed approval and reserved names")
        let ali=opened.rows.first{$0.title=="阿里云"}!
        let ok=try Tools.launch(ali,rule,agent:nil,cwd:dir.path)
        precondition(ok)
        var expired=ali;expired.credential?.expires=now-1
        precondition((try? Tools.launch(expired,rule,agent:nil,cwd:dir.path))==nil)
        var custom=opened.rows.first{$0.title=="自定义"}!
        precondition(custom.api.items(custom).map{$0.review}==["CLIENT_ID","CLIENT_SECRET","SERVICE_REGION = east","SERVICE_HOST = app.example.org"])
        custom.credential?.fields[0].name="PATH"
        precondition(rule.issue(custom,others:[]) != nil)
        custom.credential?.fields[0].name="CLIENT_SECRET"
        precondition(rule.issue(custom,others:[]) != nil)
        var rotated=ali;rotated.credential?.identifier="new-id"
        m.perform("edit",row:rotated);precondition(!m.problem.isEmpty && !m.savingChanges);m.problem=""
        rotated.secret="new-secret"
        m.perform("edit",row:rotated);precondition(!m.problem.isEmpty && !m.savingChanges);m.problem=""
        rotated.credential?.token="new-token"
        m.perform("edit",row:rotated);try await wait()
        let changed=m.rows.first{$0.id==ali.id}!
        precondition(changed.history==1 && changed.secret==rotated.secret && changed.api==rotated.api)
        print("PASS scoped subprocess env, expiry refusal, custom field restrictions, atomic rotation and history")
        let test=Process();test.executableURL=URL(fileURLWithPath:"/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli")
        test.arguments=["export",vault.path];test.standardError=FileHandle.nullDevice
        let input=Pipe(),output=Pipe();test.standardInput=input;test.standardOutput=output
        try test.run();try input.fileHandleForWriting.write(contentsOf:Data((pw+"\n").utf8));try input.fileHandleForWriting.close()
        let xml=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        test.waitUntilExit()
        precondition(test.terminationStatus==0 && xml.contains("new-id") && xml.contains("new-token") && xml.contains("Cove Value · CLIENT_SECRET"))
        print("PASS KeePassXC independent readback")
    }
}

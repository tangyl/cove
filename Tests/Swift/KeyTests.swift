import AppKit

/// Tests only synthetic identities, a disposable database and a private agent.
@main struct KeyTests {
    static func run(_ path:String,_ args:[String],_ env:[String:String]=[:])throws->String{
        let p=Process(),out=Pipe()
        p.executableURL=URL(fileURLWithPath:path);p.arguments=args;p.environment=env
        p.standardInput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice;p.standardOutput=out
        try p.run()
        let data=out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        precondition(p.terminationStatus==0)
        return String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
    }
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(120);setbuf(stdout,nil)
        let fm=FileManager.default
        let tmp=URL(fileURLWithPath:"/private/tmp").appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:tmp)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let query=try VaultCLI.query("create",["api-key","--title","Test","--env","DEMO_TOKEN","--env","DEMO_HOST","--alias","demo","--program","demo-cli"])
        let spec=try EntryRequest(query)
        let blank=spec.blankRow(group:"root")
        precondition(blank.tool==nil && blank.user=="DEMO_TOKEN" && blank.secret.isEmpty && blank.api.fields.first?.visibleSetting==true)
        precondition(spec.suggestion(for:"单密钥")?.alias=="demo" && spec.suggestion(for:"单密钥")?.program=="demo-cli")
        precondition(!ToolRule.directAlias("create"))
        for name in EntryRequest.providers.keys{
            let item=try EntryRequest(VaultCLI.query("create",["api-key","--template",name])).blankRow(group:"root")
            precondition(item.tool==nil && item.secret.isEmpty && item.api.identifier.isEmpty && item.api.token.isEmpty)
            precondition(item.api.fields.filter{!$0.visibleSetting}.allSatisfy{$0.value.isEmpty})
        }
        for args in [[],["api-key","--token","value"],["api-key","--key","value"],["api-key","--secret","value"],
                     ["api-key","--env","DEMO_TOKEN=value"],["api-key","--env","DYLD_TEST_KEY"],["api-key","--env","DEMO_HOST"],
                     ["api-key","--env","FOO_KEY","--env","FOO_KEY"],["api-key","--program","/tmp/demo"],
                     ["api-key","--program","sh -c"],["api-key","--title","a\nb"],["api-key","--title","a","--title","b"],
                     ["api-key","--template","gitlab","--program","gh"],["api-key","--alias","create"],
                     ["ssh-key","--file","/tmp/file"],["ssh-key","--env","MY_TOKEN"],["ssh-key","--program","demo"],["api-key","value"]]{
            precondition((try? VaultCLI.query("create",args))==nil)
        }
        print("PASS CLI templates start empty, suggested rules disabled, credential inputs and control variables rejected")
        let m=Library(),socket=tmp.appendingPathComponent("cli")
        let file=tmp.appendingPathComponent("test.kdbx"),pw=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        try db.blob!.write(to:file)
        m.file=file;m.workerURL=worker;m.backupDirectory=tmp.appendingPathComponent("backups")
        var shown=0
        m.showMainForEntry={shown+=1}
        try LocalLink.start(socket){h in
            guard let q=try? PipeIO.read(h) else{return}
            let done=DispatchSemaphore(value:0)
            Task{@MainActor in await m.cliRequest(q,h);done.signal()}
            done.wait()
        }
        func call(_ q:Msg)async throws->Msg{
            try await Task.detached{
                let h=try LocalLink.link(socket)
                defer{try? h.close()}
                try PipeIO.send(q,h);return try PipeIO.read(h)
            }.value
        }
        var injected=query;injected["secret"]="value"
        let bad=try await call(injected)
        precondition(bad["error"] != nil && shown==0 && m.creation==nil)
        let pending=try await call(query)
        precondition(!m.opened && m.draft==nil && m.creation != nil && pending.count==1 && pending["status"] != nil && shown==1)
        let competing=try await call(query)
        precondition(competing["error"] != nil && shown==1)
        m.lock()
        precondition(m.creation==nil)
        let second=try await call(query)
        precondition(second["status"] != nil)
        m.opened=true;m.groups=db.groups;m.password=pw;m.bytes=db.blob
        try m.presentCreation()
        precondition(m.draft?.tool==nil && m.draft?.secret=="" && m.draft?.user=="DEMO_TOKEN")
        m.finishDraft();m.draft=nil
        let ssh=try await call(VaultCLI.query("create",["ssh-key","--title","Local","--alias","local"]))
        precondition(ssh["status"] != nil && m.draft?.kind=="SSH 密钥" && m.draft?.tool==nil && m.rows.isEmpty)
        precondition((try? Store.read(file))==db.blob)
        m.finishDraft();m.draft=nil
        print("PASS signed request, locked handoff, cancellation, duplicate refusal, no vault write on opening a draft")

        let pair=try SSHKeyPair.generate(),other=try SSHKeyPair.generate()
        let privateURL=tmp.appendingPathComponent("generated"),pub=privateURL.appendingPathExtension("pub")
        try Data(pair.secret.utf8).write(to:privateURL)
        let systemPublic=try run("/usr/bin/ssh-keygen",["-y","-P","","-f",privateURL.path])
        precondition(pair.publicKey==systemPublic && pair.publicKey != other.publicKey)
        let imported=try SSHKeyPair.load(privateURL)
        precondition(imported.publicKey==pair.publicKey && imported.secret==pair.secret)
        try Data((pair.publicKey+" demo@test\n").utf8).write(to:pub)
        let match=try SSHKeyPair.load(privateURL)
        precondition(match.publicKey==pair.publicKey+" demo@test")
        for invalid in [other.publicKey,pair.publicKey+"\n"+other.publicKey,"bad"]{
            try Data(invalid.utf8).write(to:pub)
            precondition((try? SSHKeyPair.load(privateURL))==nil)
        }
        let link=tmp.appendingPathComponent("link")
        try fm.createSymbolicLink(at:link,withDestinationURL:privateURL)
        precondition((try? SSHKeyPair.load(link))==nil && (try? SSHKeyPair.load(pub))==nil)
        for algorithm in ["ed25519","rsa","ecdsa"]{
            let path=tmp.appendingPathComponent(algorithm)
            let password=algorithm=="ed25519" ? "temporary":""
            _=try run("/usr/bin/ssh-keygen",["-q","-t",algorithm,"-C","unit-test","-N",password,"-f",path.path])
            let local=try SSHKeyPair.load(path)
            precondition(local.publicKey.hasSuffix(" unit-test") && KeyInfo(local.secret)?.encrypted == !password.isEmpty)
        }
        print("PASS Ed25519 read by system OpenSSH, RSA/ECDSA and passphrase imports, paired public comment, missing .pub, mismatches and links")
        let socketPath=tmp.appendingPathComponent("agent").path
        let agent=Process();agent.executableURL=URL(fileURLWithPath:"/usr/bin/ssh-agent")
        agent.arguments=["-D","-a",socketPath];agent.environment=[:];agent.standardOutput=FileHandle.nullDevice;agent.standardError=FileHandle.nullDevice
        try agent.run()
        defer{if agent.isRunning{agent.terminate()};agent.waitUntilExit()}
        for _ in 0..<100 where !fm.fileExists(atPath:socketPath){try await Task.sleep(for:.milliseconds(20))}
        let rule=ToolRule(alias:"local")
        let key=Row(group:db.groups[0].id,title:"Local",secret:pair.secret,kind:"SSH 密钥",tool:rule,sshPublicKey:match.publicKey)
        let ok=try Tools.launch(key,rule,agent:socketPath,cwd:"")
        let agentKeys=try AgentInventory.fingerprints(socketPath)
        precondition(ok && agentKeys==[key.sshInfo!.fingerprint])
        try Data((pair.publicKey+"\n").utf8).write(to:pub)
        _=try run("/usr/bin/ssh-add",["-T",pub.path],["SSH_AUTH_SOCK":socketPath])
        print("PASS disposable ssh-agent signed and verified using generated identity")
        m.perform("edit",row:key)
        let id=m.chosen
        for user in ["first","second"]{
            let server=ServerInfo(address:"lab.example.com",transport:user=="first" ? "SSH":"SFTP",keyID:id)
            m.perform("edit",row:Row(group:key.group,title:"Host",user:user,kind:"服务器",server:server))
        }
        precondition(m.usingSSHKey(id).count==2 && m.problem.isEmpty)
        for _ in 0..<600 where m.savingChanges{try await Task.sleep(for:.milliseconds(30))}
        let check=try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker)
        var stored=check.rows.first{$0.id==id}!
        precondition(stored.sshPublicKey==match.publicKey && stored.secret==pair.secret && stored.publicIdentity==match.publicKey)
        precondition(check.rows.filter{$0.server?.keyID==id && $0.secret.isEmpty}.count==2)
        stored.sshPublicKey=nil
        precondition(stored.publicIdentity==pair.publicKey)
        stored.sshPublicKey=other.publicKey
        precondition(stored.publicIdentity==nil && rule.issue(stored,others:[]) != nil)
        stored.secret=other.secret
        m.perform("edit",row:stored)
        precondition(!m.problem.isEmpty && !m.savingChanges)
        m.problem="";m.moveToTrash([id]);precondition(!m.problem.isEmpty && !m.savingChanges)
        print("PASS encrypted KDBX roundtrip, legacy public derivation, two host links, mismatch, rotation and deletion guards")
    }
}

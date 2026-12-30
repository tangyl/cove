import Foundation

@main struct KubeTests{
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);setbuf(stdout,nil);alarm(100)
        let args=CommandLine.arguments
        let dir=Bundle.main.executableURL!.deletingLastPathComponent()
        let socket=dir.appendingPathComponent("kube.sock")
        if args.count==3,args[1]=="--cove-kube-exec"{
            // Probe one additional redemption from the very same genuine process.
            let first=try LocalLink.link(socket)
            let q=["origin":"cove-kube","ticket":args[2],"info":ProcessInfo.processInfo.environment["KUBERNETES_EXEC_INFO"] ?? ""]
            try PipeIO.send(q,first)
            guard let payload=try PipeIO.read(first,limit:65536)["credential"],let bytes=Data(base64Encoded:payload) else{exit(1)}
            let replay=try LocalLink.link(socket)
            try PipeIO.send(q,replay)
            let denied=try PipeIO.read(replay,limit:65536)
            precondition(denied["credential"]==nil && denied["error"] != nil)
            try FileHandle.standardOutput.write(contentsOf:bytes);exit(0)
        }
        if args.count>2 {Tools.cli(socketURL:socket,arguments:Array(args.dropFirst()))}
        let worker=URL(fileURLWithPath:args[1])
        let parser=KubectlParser()
        for words in [["get","pods"],["--context","work","get","nodes"],["-n","team","get","po","-o","wide"],["get","pods","-A"]]{
            precondition(parser.parse(words) == .remember)
        }
        for words in [["get","deploy"],["logs","api","-f"],["exec","-it","api","--","sh"],["port-forward","api","8080:80"],["apply","-f","app.yaml"],["patch","deployment","app","-p","{}"],["scale","deploy/x","--replicas=2"],["delete","po","test"]]{
            precondition(parser.parse(words) == .once)
        }
        for words in [["get","secret"],["get","secrets/a"],["get","secrets.v1"],["get","pods,secret"],["get","pod/a","secret/key"],["get","pods","--raw=/"],["config","view","--raw"],["get","pods","--kubeconfig=x"],["get","pods","--as=foo"],["get","pods","-s","x"],["get","pods","--token","x"],["exec","pod","--server=x","--","id"],["get","pods","--insecure-skip-tls-verify"],["get","po","--context=x","--context=y"],["get","pods","--v=9"],["get","pods","-o","go-template-file=x"],["plugin","x"],["delete","secrets","--all"],["apply","-f","https://invalid"]]{precondition(parser.parse(words) == .deny,words.description)}
        precondition(AWSParser().parse(["eks","get-token","--cluster-name","test"]) == .deny)
        print("PASS kubectl access grammar, credentials, override and secret guards")
        let env=ProcessInfo.processInfo.environment
        let port=Int(env["KUBE_TEST_PORT"] ?? "") ?? 1
        let ca=try env["KUBE_TEST_CA"].map{try Data(contentsOf:URL(fileURLWithPath:$0)).base64EncodedString()}
        let raw="""
        apiVersion: v1
        kind: Config
        current-context: work
        clusters:
        - name: demo
          cluster:
            server: https://127.0.0.1:\(port)
            \(ca.map{"certificate-authority-data: "+$0} ?? "")
        users:
        - name: alice
          user: {token: MOCK_KUBE_TOKEN}
        - name: bad
          user: {exec: {command: /usr/bin/false}}
        - name: bob
          user: {token: SECOND_TEST_TOKEN}
        contexts:
        - name: work
          context: {cluster: demo, user: alice, namespace: team}
        - name: denied
          context: {cluster: demo, user: bad}
        - name: other
          context: {cluster: demo, user: bob}
        """
        let imported=try KubeImport.parse(Data(raw.utf8),worker:worker)
        precondition(imported.issues.count==1 && imported.profiles.count==2)
        let bad=raw.replacingOccurrences(of:"server:",with:"insecure-skip-tls-verify: true\n    server:")
        let rejected=try KubeImport.parse(Data(bad.utf8),worker:worker)
        precondition(rejected.profiles.isEmpty)
        let duplicates=raw+"\ncontexts: []"
        precondition((try? KubeImport.parse(Data(duplicates.utf8),worker:worker))==nil)
        let files=raw.replacingOccurrences(of:"token: MOCK_KUBE_TOKEN",with:"tokenFile: local-token")
        let preview=try KubeImport.parse(Data(files.utf8),worker:worker)
        precondition(preview.files==["local-token"] && preview.profiles.count==1)
        print("PASS YAML multicontext, duplicate keys, TLS, no external reads or plugin execution")
        if let ca{
            let key=try Data(contentsOf:dir.appendingPathComponent("test.key")).base64EncodedString()
            let pair=raw.replacingOccurrences(of:"token: MOCK_KUBE_TOKEN",with:"client-certificate-data: "+ca+", client-key-data: "+key)
            let tls=try KubeImport.parse(Data(pair.utf8),worker:worker)
            precondition(tls.profiles.first?.privateKey != nil && tls.profiles.first?.expires != nil)
            let invalid=pair.replacingOccurrences(of:key,with:ca)
            let missing=try KubeImport.parse(Data(invalid.utf8),worker:worker)
            precondition(missing.profiles.count==1 && missing.issues.count==2)
            let cloud=raw.replacingOccurrences(of:"https://127.0.0.1:"+String(port),with:"https://abc.us-east-1.eks.amazonaws.com")
                .replacingOccurrences(of:"token: MOCK_KUBE_TOKEN",with:"exec: {command: aws, args: [--region, us-east-1, eks, get-token, --cluster-name, demo, --output, json]}")
            let eks=try KubeImport.parse(Data(cloud.utf8),worker:worker)
            precondition(eks.profiles.first?.eks?.name=="demo")
            let rogue=cloud.replacingOccurrences(of:"--output, json",with:"--endpoint-url, https://invalid.example")
            let skipped=try KubeImport.parse(Data(rogue.utf8),worker:worker)
            precondition(skipped.profiles.count==1)
            print("PASS PEM certificate and key, bad pair refusal, fixed EKS flow and untrusted exec rejection")
        }
        let path=env["KUBE_TEST_CLI"] ?? ToolRule.lookup("kubectl")
        let rule=try path.map{try KubeProfile.binding($0)}
        let pw=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        let root=db.groups[0].id
        let changes=try imported.changes(existing:[],group:root,binding:rule)
        let model=Library(),vault=dir.appendingPathComponent(UUID().uuidString+".kdbx")
        try db.blob!.write(to:vault)
        model.file=vault;model.workerURL=worker;model.opened=true;model.password=pw;model.bytes=db.blob;model.groups=db.groups
        model.backupDirectory=dir.appendingPathComponent("backups")
        var committed=false
        try model.enqueueKube(changes){committed=$0}
        for _ in 0..<1200 where model.savingChanges{try await Task.sleep(for:.milliseconds(30))}
        precondition(committed && model.scope=="kube" && model.filtered.count==2)
        let blob=try Store.read(vault)
        let disk=try Store.run(Request(op:"open",password:pw,blob:blob),worker:worker)
        precondition(model.rows.allSatisfy{model.resolved($0)==nil})
        print("PASS import queue and verified readback, category selection and generic copy isolation")
        let repeated=try imported.changes(existing:disk.rows,group:root,binding:rule,updates:true)
        precondition(disk.rows.count==2 && repeated.isEmpty && disk.rows.allSatisfy{$0.secret.isEmpty && $0.kube != nil && !$0.search.contains("TOKEN")})
        precondition(blob.range(of:Data("MOCK_KUBE_TOKEN".utf8))==nil)
        print("PASS protected KDBX round-trip, no password-field or search leakage, duplicate import")
        guard let rule else{print("SKIP no kubectl binary for live CLI");return}
        let row=try KubeProfile.select(disk.rows,alias:"kubectl",words:["kubectl","get","pods"])
        let other=try KubeProfile.select(disk.rows,alias:"kubectl",words:["kubectl","--context","other","get","pods"])
        precondition(row.kube?.context=="work" && row.id != other.id)
        precondition((try? KubeProfile.select([row,row],alias:"kubectl",words:["kubectl","get","pods"]))==nil)
        let altered=raw.replacingOccurrences(of:"MOCK_KUBE_TOKEN",with:"ROTATED")
        let newPlan=try KubeImport.parse(Data(altered.utf8),worker:worker)
        let preserve=try newPlan.changes(existing:disk.rows,group:root,binding:rule)
        let replacement=try newPlan.changes(existing:disk.rows,group:root,binding:rule,updates:true)
        precondition(preserve.isEmpty && replacement.count==1 && replacement.first?.row?.tool==nil && replacement.first?.row?.id==row.id)
        var outdated=row.kube!;outdated.expires=1
        var inactive=row;inactive.kubePayload=outdated.payload
        precondition(inactive.credentialExpired && inactive.credentialWarning != nil)
        let cmd=ExecCommand(alias:"kubectl",argv:["kubectl","get","pods"])
        let bound=try rule.resolved(dir.path)
        let binding=try CommandBinding(row,others:disk.rows,op:"exec",command:cmd,cwd:dir.path,agent:nil,requestedAgent:nil,remote:true)
        let manifest=dir.appendingPathComponent("test.yaml")
        try Data("kind: Deployment".utf8).write(to:manifest)
        let apply=["apply","-f","test.yaml"]
        let prepared=try KubePlan(row:row,rule:bound,args:apply,others:disk.rows)
        let launchApply=try KubeLaunch(prepared,ticket:UUID(),helper:args[0])
        try Data("kind: Service".utf8).write(to:manifest)
        precondition((try? launchApply.parameters(apply,cwd:dir.path))==nil)
        print("PASS changed manifest refusal, expiration warning and deliberate rotation")
        let grant=try ExecGrant(cmd,binding.row,bound,cwd:dir.path)
        let launch=try KubeLaunch(binding.kube!,ticket:UUID(),helper:args[0])
        let encoded=try JSONEncoder().encode(grant)
        for data in [encoded,launch.config]{precondition(!String(decoding:data,as:UTF8.self).contains("MOCK_KUBE_TOKEN"))}
        let summary=CommandSummary(op:"exec",rule:bound,args:["--context","secret-value","get","pods","secret-value"])
        precondition(!summary.text.contains("secret-value") && summary.text.contains("get"))
        let entry=try ApprovalEntry(row:row,rule:bound,op:"exec",args:["get","pods"],paths:["/bin/zsh"],scope:.session)
        var book=ApprovalBook();book.remember(entry);book.prune(disk.rows);precondition(book.active.count==1)
        var changed=row;changed.kubePayload=row.kubePayload?.replacingOccurrences(of:"MOCK_KUBE_TOKEN",with:"ROTATED")
        book.prune([changed]);precondition(book.active.isEmpty)
        print("PASS exact context, revocation, redacted journal and secret-free grant")
        guard port>1 else{print("SKIP local TLS fixture not requested");return}
        let file=dir.appendingPathComponent(UUID().uuidString+".kdbx");try blob.write(to:file)
        try LocalLink.start(socket){h in
            do{
                let msg=try PipeIO.read(h,limit:32768)
                if msg["origin"]=="cove-kube"{KubeTickets.shared.respond(msg,h);return}
                guard let caller=Caller(h),let input=LockedRequest(msg) else{throw Failure.invalid}
                let op=try LockedOperation.prepare(input,caller:caller,file:file,worker:worker,password:pw,snapshot:LockedSnapshot(input,file:file))
                let ui=op.confirmation()
                precondition(!ui.canRemember && ui.subject=="work" && !String(describing:ui).contains("MOCK_KUBE_TOKEN"))
                _=try op.deliver(h){Caller(h)==caller}
            }catch{print("Test server",error);try? PipeIO.send(["error":"test refused"],h)}
        }
        guard let plan=binding.kube,let parent=Caller.ProcessInfo(getpid()) else{throw Failure.invalid}
        let id=KubeTickets.shared.issue(plan,for:parent)
        let info:[String:Any]=["apiVersion":KubePlan.version,"kind":"ExecCredential","spec":["cluster":["server":plan.profile.server,"certificate-authority-data":plan.profile.ca]]]
        let data=try JSONSerialization.data(withJSONObject:info)
        precondition(plan.accepts(data))
        let incorrect=String(decoding:data,as:UTF8.self).replacingOccurrences(of:"127.0.0.1",with:"127.0.0.2")
        precondition(!plan.accepts(Data(incorrect.utf8)))
        let fake=Process(),read=Pipe()
        fake.executableURL=Bundle.main.executableURL;fake.environment=["KUBERNETES_EXEC_INFO":String(decoding:data,as:UTF8.self)]
        fake.arguments=["--cove-kube-exec",id.uuidString];fake.standardOutput=read
        try fake.run();fake.waitUntilExit()
        precondition(fake.terminationStatus != 0 && read.fileHandleForReading.readDataToEndOfFile().isEmpty)
        KubeTickets.shared.discard(id)
        print("PASS direct helper and wrong destination refused")
        let p=Process(),out=Pipe()
        p.executableURL=Bundle.main.executableURL;p.currentDirectoryURL=dir
        p.arguments=["cove","kubectl","get","pods","-o","name"];p.standardOutput=out
        try p.run();p.waitUntilExit()
        let bytes=out.fileHandleForReading.readDataToEndOfFile()
        precondition(p.terminationStatus==0 && String(decoding:bytes,as:UTF8.self).contains("pod/mock-pod"))
        print("PASS signed locked CLI, verified parent, one-time ExecCredential and local TLS kubectl")
    }
}

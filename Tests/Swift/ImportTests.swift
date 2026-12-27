import Foundation

@main struct ImportTests {
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(90)
        let dir=URL(fileURLWithPath:"/private/tmp").appendingPathComponent(UUID().uuidString)
        let fm=FileManager.default
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:dir)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1])
        let pw=UUID().uuidString,db=try Store.run(Request(op:"create",password:pw),worker:worker)
        let root=db.groups.first!.id
        let privateFile=dir.appendingPathComponent("legacy")
        let gen=Process();gen.executableURL=URL(fileURLWithPath:"/usr/bin/ssh-keygen")
        gen.arguments=["-t","rsa","-b","2048","-m","PEM","-N","","-q","-C","test","-f",privateFile.path]
        gen.environment=[:];try gen.run();gen.waitUntilExit();precondition(gen.terminationStatus==0)
        let source=try Data(contentsOf:privateFile)
        let p=try SSHKeyPair.load(privateFile)
        precondition(p.publicKey.hasPrefix("ssh-rsa ") && p.publicKey.hasSuffix(" test"))
        for name in ["first","second","third"]{
            let key=try SSHKeyPair.generate()
            let url=dir.appendingPathComponent(name)
            try Data(key.secret.utf8).write(to:url)
            try Data((key.publicKey+"\n").utf8).write(to:url.appendingPathExtension("pub"))
        }
        let batch=try SSHBatch(directory:dir,existing:[],group:root)
        precondition(batch.additions.count==4 && batch.total==4)
        let m=Library(),file=dir.appendingPathComponent("mock.kdbx")
        try db.blob!.write(to:file)
        m.opened=true;m.password=pw;m.file=file;m.bytes=db.blob;m.groups=db.groups;m.workerURL=worker
        m.backupDirectory=dir.appendingPathComponent("Backups")
        let originalPublic=try Data(contentsOf:dir.appendingPathComponent("first.pub"))
        try Data(p.publicKey.utf8).write(to:dir.appendingPathComponent("first.pub"))
        do{try m.enqueueSSH(batch,from:dir){_ in preconditionFailure()};preconditionFailure()}catch Failure.conflict{}
        precondition(!m.savingChanges && m.rows.isEmpty && (try? Data(contentsOf:file))==db.blob)
        try originalPublic.write(to:dir.appendingPathComponent("first.pub"))
        var done=false
        try m.enqueueSSH(batch,from:dir){done=$0}
        precondition(m.savingChanges && m.pendingWrites==4)
        for _ in 0..<1000 where m.savingChanges{try await Task.sleep(for:.milliseconds(30))}
        precondition(done && !m.savingChanges && m.scope=="ssh" && m.rows.count==4)
        let backups=VaultBackups(root:m.backupDirectory,file:file)
        let files=try fm.contentsOfDirectory(at:backups.folder,includingPropertiesForKeys:nil)
        precondition(files.count==1 && (try? Data(contentsOf:files[0]))==db.blob)
        print("PASS single batch, stale source refusal, encrypted original backup, verified save callback")
        let disk=try Store.run(Request(op:"open",password:pw,blob:Store.read(file)),worker:worker)
        precondition(disk.rows.count==4 && disk.rows.allSatisfy{$0.sshInfo != nil && $0.sshPublicKey != nil && $0.tool==nil})
        precondition(disk.rows.contains{$0.title=="legacy" && Data($0.secret.utf8)==source && $0.sshPublicKey==p.publicKey})
        let repeated=try SSHBatch(directory:dir,existing:disk.rows,group:root)
        precondition(repeated.additions.isEmpty && repeated.duplicates==4 && repeated.verified==4)
        let link=dir.appendingPathComponent("link")
        try fm.createSymbolicLink(at:link,withDestinationURL:privateFile)
        try Data(p.publicKey.utf8).write(to:link.appendingPathExtension("pub"))
        try Data(p.publicKey.utf8).write(to:dir.appendingPathComponent("first.pub"))
        let bad=try SSHBatch(directory:dir,existing:disk.rows,group:root)
        precondition(bad.rejected==2 && bad.duplicates==3 && bad.additions.isEmpty)
        precondition((try? Data(contentsOf:privateFile))==source)
        print("PASS native RSA PEM, original bytes, four-key KDBX roundtrip, duplicate, symlink and mismatch guards")
    }
}

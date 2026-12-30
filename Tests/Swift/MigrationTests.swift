import AppKit

@main struct MigrationTests {
    // End-to-end input created independently by KeePassXC, with no user files.
    static func fixture(_ file:URL,password:String)throws->Data{
        let source=file.deletingPathExtension().appendingPathExtension("xml")
        let xml="<KeePassFile><Meta><DatabaseName>Fixture</DatabaseName></Meta><Root><Group><Name>Fixture</Name><Entry><UUID>"+Data(UUID().uuidString.utf8.prefix(16)).base64EncodedString()+"</UUID><String><Key>Title</Key><Value>Fixture</Value></String><String><Key>Password</Key><Value>synthetic</Value></String></Entry></Group></Root></KeePassFile>"
        try Data(xml.utf8).write(to:source)
        let p=Process(),pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:"/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli")
        p.arguments=["import","-p",source.path,file.path]
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice;p.standardInput=pipe
        try p.run()
        try pipe.fileHandleForWriting.write(contentsOf:Data((password+"\n"+password+"\n").utf8))
        try pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        precondition(p.terminationStatus==0)
        return try Store.read(file)
    }
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);setbuf(stdout,nil)
        let fm=FileManager.default,dir=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),file=dir.appendingPathComponent("demo.kdbx")
        let store=VaultBackups(root:dir.appendingPathComponent("Backups"),file:file)
        let pw=UUID().uuidString,source=try fixture(file,password:pw)
        let opened=try Store.run(Request(op:"open",password:pw,blob:source),worker:worker)
        precondition(opened.version=="3.1" && opened.rows.count==1)
        let m=Library()
        m.file=file;m.workerURL=worker;m.backupDirectory=store.root
        func enter(){
            m.opened=true;m.managingBackups=true;m.password=pw;m.format=opened.version
            m.bytes=source;m.rows=opened.rows;m.groups=opened.groups
        }
        enter()
        func checkDisk(_ data:Data)throws{
            let disk=try Store.read(file)
            precondition(data==disk)
        }
        func change(_ expected:Data,_ backup:BackupItem?=nil)async throws{
            _=try await m.changeFormat(store,expected:expected,rollback:backup,master:pw)
        }
        do{
            _=try await m.changeFormat(store,expected:source,rollback:nil,master:"incorrect")
            fatalError("no authorization")
        }catch PINIssue.master{}
        m.pendingWrites=1
        do{try await change(source);fatalError()}catch Failure.conflict{}
        m.pendingWrites=0;m.hasCloudConflict=true
        do{try await change(source);fatalError()}catch Failure.conflict{}
        m.hasCloudConflict=false
        let locked=Task{@MainActor in try await change(source)}
        while !m.busy{await Task.yield()}
        m.lock()
        do{try await locked.value;fatalError("committed after lock")}catch MigrationIssue.locked{}
        try checkDisk(source)
        precondition(!m.opened && !m.mergeWriting && m.bytes==nil)
        enter()
        let blocked=try FormatMigration.prepare(archive:store,source:source,rollback:nil,password:pw,worker:worker)
        try fm.createDirectory(at:store.folder,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:store.formatFolder,withDestinationURL:dir)
        do{try blocked.commit();fatalError("symlink backup")}catch MigrationIssue.backup{}
        try checkDisk(source)
        try fm.removeItem(at:store.formatFolder)
        let newer=try Store.run(Request(op:"star",password:pw,blob:source,row:opened.rows[0]),worker:worker).blob!
        try newer.write(to:file,options:.atomic)
        do{try blocked.commit();fatalError("concurrent change")}catch Failure.conflict{}
        try checkDisk(newer)
        try source.write(to:file,options:.atomic)
        print("PASS wrong password, unsaved edits, conflict, lock during conversion, unsafe backup directory and concurrent writer")
        try await change(source)
        let target=m.bytes!,list=try store.list()
        try checkDisk(target)
        precondition(list.count==1 && m.format=="4.1" && m.rows[0].id==opened.rows[0].id && m.rows[0].secret=="synthetic")
        let point=store.rollbackPoint(in:list,for:target)!
        let attributes=try fm.attributesOfItem(atPath:point.url.path)
        precondition((attributes[.posixPermissions] as? NSNumber)?.intValue==0o600)
        let bytes=try store.original(point,current:target)
        precondition(bytes==source && store.candidates(list,now:Date().addingTimeInterval(86400*800)).isEmpty)
        let changed=try Store.run(Request(op:"star",password:pw,blob:target,row:opened.rows[0]),worker:worker).blob!
        precondition(store.rollbackPoint(in:list,for:changed)==nil)
        do{_=try store.original(point,current:changed);fatalError()}catch MigrationIssue.changed{}
        while m.checking{try await Task.sleep(nanoseconds:10_000_000)}
        let rollback=try FormatMigration.prepare(archive:store,source:target,rollback:point,password:pw,worker:worker)
        try newer.write(to:point.url,options:.atomic)
        do{try rollback.commit();fatalError("replaced backup")}catch MigrationIssue.changed{}
        try checkDisk(target)
        let modified=try store.list()[0]
        do{_=try store.original(modified,current:target);fatalError("bad digest")}catch MigrationIssue.changed{}
        try source.write(to:point.url,options:.atomic)
        let restored=try store.list()[0]
        try await change(target,restored)
        try checkDisk(source)
        let final=try store.list()
        precondition(final.count==2 && m.format=="3.1" && m.rows[0].secret=="synthetic")
        precondition(final.contains{$0.formatLabel=="回滚前" && (try? Data(contentsOf:$0.url))==target})
        print("PASS UI model 3.1 -> 4.1 -> original bytes, vault identity, restricted snapshots, retention, later edits and replaced backup refused")
        m.lock()
    }
}

import AppKit
@main struct FileTests{
    @MainActor static func main()async throws{
        umask(0o077);signal(SIGPIPE,SIG_IGN);setbuf(stdout,nil)
        if CommandLine.arguments.count>2{Tools.cli(socketURL:URL(fileURLWithPath:CommandLine.arguments[1]),arguments:Array(CommandLine.arguments.dropFirst(2)))}
        let fm=FileManager.default,tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:tmp)}
        #if TESTING
        defer{try? fm.removeItem(at:Store.backups)}
        #endif
        let worker=URL(fileURLWithPath:CommandLine.arguments[1]),file=tmp.appendingPathComponent("demo.kdbx")
        let pw=UUID().uuidString
        let db=try Store.run(Request(op:"create",password:pw),worker:worker)
        try db.blob!.write(to:file)
        let source=tmp.appendingPathComponent("recovery.bin"),out=tmp.appendingPathComponent("export.bin")
        var bytes=Data(count:1024*1024)
        bytes.withUnsafeMutableBytes{raw in arc4random_buf(raw.baseAddress,raw.count)}
        try bytes.write(to:source)
        let second=tmp.appendingPathComponent("second.bin")
        try bytes.write(to:second)
        let sym=tmp.appendingPathComponent("sym")
        try fm.createSymbolicLink(at:sym,withDestinationURL:source)
        precondition((try? FileImport.read([file],vault:file))==nil)
        precondition((try? FileImport.read([sym],vault:file))==nil)
        let m=Library()
        m.opened=true;m.file=file;m.workerURL=worker;m.bytes=db.blob;m.password=pw;m.groups=db.groups;m.backupDirectory=tmp.appendingPathComponent("backups")
        m.perform("importFiles",imports:try FileImport.read([source,second],vault:file))
        for _ in 0..<1200 {if !m.busy && !m.checking{break};try await Task.sleep(for:.milliseconds(50))}
        precondition(m.problem.isEmpty && m.rows.count==1 && m.scope=="files",m.problem)
        m.query="recovery.bin";precondition(m.filtered.count==1)
        let r=m.selected!,info=r.attachments![0]
        precondition(!BrowserPolicy.matches(r,"https://example.com") && info.digest==FileInfo.hash(bytes))
        let result=try Store.run(Request(op:"exportFile",password:pw,blob:Store.read(file),name:info.name,ids:[r.id]),worker:worker)
        try info.write(result.attachment!,to:out)
        let exported=try Data(contentsOf:out)
        precondition(exported==bytes && (try? info.write(bytes,to:out))==nil)
        let permissions=try fm.attributesOfItem(atPath:out.path)[.posixPermissions] as? Int
        precondition(permissions==0o600)
        print("PASS Swift batch import, search, export, 0600 permissions, no overwrite, source symlink and self-import refusal")
        let cli=Process(),input=Pipe()
        cli.executableURL=URL(fileURLWithPath:"/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli")
        let independent=tmp.appendingPathComponent("test.bin")
        cli.arguments=["attachment-export","-q",file.path,r.title,info.name,independent.path]
        cli.standardInput=input;cli.standardOutput=FileHandle.nullDevice;cli.standardError=FileHandle.nullDevice
        try cli.run();try input.fileHandleForWriting.write(contentsOf:Data((pw+"\n").utf8));try input.fileHandleForWriting.close()
        cli.waitUntilExit()
        let check=try Data(contentsOf:independent)
        precondition(cli.terminationStatus==0 && check==bytes)
        print("PASS KeePassXC independent attachment extraction and byte comparison")
        let top=tmp.appendingPathComponent("Tree"),child=top.appendingPathComponent("sub"),empty=child.appendingPathComponent("empty")
        try fm.createDirectory(at:empty,withIntermediateDirectories:true)
        try bytes.write(to:child.appendingPathComponent("restore.bin"))
        try Data("hidden".utf8).write(to:top.appendingPathComponent(".backup"))
        for bad in ["../vault","/tmp/secret","a/./key","a//key","a/../x","foo:bar","a\\b"]{precondition(!PackageCopy.safe(bad))}
        let socket=tmp.appendingPathComponent("test.sock")
        try LocalLink.start(socket){handle in
            guard let query=try? PipeIO.read(handle,limit:32768) else{return}
            let done=DispatchSemaphore(value:0)
            Task{@MainActor in
                defer{done.signal()}
                await m.cliRequest(query,handle)
            }
            done.wait()
        }
        let binary=CommandLine.arguments[0]
        func run(_ args:[String],_ command:String="cp")async throws->(Int32,String){
            try await Task.detached{
                let p=Process(),log=Pipe()
                p.executableURL=URL(fileURLWithPath:binary);p.arguments=[socket.path,"cove",command]+args
                p.standardInput=FileHandle.nullDevice;p.standardOutput=log;p.standardError=log
                try p.run();p.waitUntilExit()
                return (p.terminationStatus,String(decoding:log.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self))
            }.value
        }
        let uri="cove://Demo"
        let refused=try await run([top.path,uri])
        precondition(refused.0 != 0 && refused.1.contains("-r"),refused.1)
        let ok=try await run(["-r",top.path,uri])
        precondition(ok.0==0,ok.1)
        let pack=m.rows.first{$0.title=="Demo"}!
        let copies=pack.attachments!
        precondition(copies.count==2 && copies.contains{$0.name=="sub/restore.bin"})
        let dst=tmp.appendingPathComponent("Recovered")
        let no=try await run(["-r",uri,dst.path])
        precondition(no.0 != 0 && no.1.contains("TEST deny") && !fm.fileExists(atPath:dst.path),no.1)
        let overwrite=try await run([source.path,uri+"/sub/restore.bin"])
        precondition(overwrite.0 != 0 && overwrite.1.contains("TEST deny") && pack==m.rows.first{$0.id==pack.id},overwrite.1)
        let single=try await run([uri+"/.backup",out.path])
        precondition(single.0 != 0 && single.1.contains("TEST deny"),single.1)
        let unchanged=try Data(contentsOf:out)
        precondition(unchanged==bytes)
        let exportedPack=try Store.run(Request(op:"exportPackage",password:pw,blob:Store.read(file),ids:[pack.id]),worker:worker)
        let dest=try PackageDestination(dst,whole:true,vault:file)
        try dest.publish(copies,contents:exportedPack.contents!,directories:pack.directories!)
        let round=try Data(contentsOf:dst.appendingPathComponent("sub/restore.bin"))
        precondition(round==bytes && fm.fileExists(atPath:dst.appendingPathComponent("sub/empty").path))
        precondition((try? PackageDestination(sym,whole:false,vault:file))==nil)
        precondition((try? PackageDestination(file,whole:false,vault:file))==nil)
        print("PASS signed cove cp -r, directories, empty subfolder, hidden file, export/overwrite rejected without approval, byte readback")
        let rootLS=try await run([],"ls")
        precondition(rootLS.0==0 && rootLS.1.contains("Demo") && !rootLS.1.contains("restore.bin"),rootLS.1)
        let list=try await run([uri],"ls")
        precondition(list.0==0 && list.1.contains("sub/") && !list.1.contains("restore.bin"),list.1)
        let search=try await run([r.title],"search")
        precondition(search.0==0 && search.1.contains(r.title) && !search.1.contains("restore.bin"),search.1)
        let doctor=try await run([],"doctor")
        precondition(doctor.0==0 && doctor.1.contains("程序绑定") && !doctor.1.contains(r.id))
        print("PASS signed CLI doctor and metadata search")
        let tree=try await run([uri],"tree")
        precondition(tree.0==0 && tree.1.contains("restore.bin") && tree.1.contains("empty/"),tree.1)
        let status=try await run([],"status")
        precondition(status.0==0 && status.1.contains("已解锁"),status.1)
        let before=try Store.read(file)
        let zero=child.appendingPathComponent("zero")
        try Data().write(to:zero)
        let plan=try await run(["-rn","--dry-run",top.path,uri])
        precondition(plan.0==0 && plan.1.contains("跳过  sub/restore.bin") && plan.1.contains("新增  sub/zero"),plan.1)
        let preview=try await run(["--dry-run",source.path,uri+"/sub/restore.bin"])
        precondition(preview.0==0 && preview.1.contains("覆盖"),preview.1)
        let skip=try await run(["-n",source.path,uri+"/sub/restore.bin"])
        let same=try Store.read(file)
        precondition(skip.0==0 && skip.1.contains("跳过") && same==before,skip.1)
        let noReplace=try await run(["-n",uri+"/.backup",out.path])
        precondition(noReplace.0==0 && noReplace.1.contains("跳过"),noReplace.1)
        let mixed=try await run(["-r","-n",top.path,uri])
        precondition(mixed.0==0 && mixed.1.contains("跳过 2"),mixed.1)
        let updated=m.rows.first{$0.id==pack.id}!
        precondition(updated.attachments?.contains(where:{$0.name=="sub/zero" && $0.size==0})==true)
        let asFolder=tmp.appendingPathComponent("backup")
        try fm.createDirectory(at:asFolder,withIntermediateDirectories:true)
        let existing=asFolder.appendingPathComponent("Demo")
        try fm.moveItem(at:dst,to:existing)
        let marker=existing.appendingPathComponent("sub/restore.bin")
        try Data("preserve".utf8).write(to:marker)
        let previewOut=try await run(["--dry-run","-nr",uri,asFolder.path])
        precondition(previewOut.0==0 && previewOut.1.contains("跳过  sub/restore.bin") && previewOut.1.contains("新增  sub/zero"),previewOut.1)
        let target=existing.appendingPathComponent("sub/zero")
        precondition(!fm.fileExists(atPath:target.path))
        let refusedMerge=try await run(["-rn",uri,asFolder.path])
        precondition(refusedMerge.0 != 0 && refusedMerge.1.contains("TEST deny") && !fm.fileExists(atPath:target.path),refusedMerge.1)
        let merge=try ExportPlan(updated,member:nil,subfolder:"",destination:existing,vault:file,skip:true)
        let contents=try Store.run(Request(op:"exportPackage",password:pw,blob:Store.read(file),ids:[pack.id]),worker:worker).contents!
        try merge.publish(contents)
        let savedZero=try Data(contentsOf:target),savedMarker=try Data(contentsOf:marker)
        precondition(savedZero.isEmpty && savedMarker==Data("preserve".utf8))
        do{try merge.publish(contents);fatalError("clobber")}catch PackageError.destination{}
        let unsafe=tmp.appendingPathComponent("unsafe")
        try fm.createDirectory(at:unsafe,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:unsafe.appendingPathComponent("sub"),withDestinationURL:tmp)
        precondition((try? ExportPlan(updated,member:nil,subfolder:"",destination:unsafe,vault:file,skip:true))==nil)
        m.managingApprovals=true;m.setPaused(.files,true);m.managingApprovals=false
        let blocked=try await run([uri+"/.backup",out.path])
        precondition(blocked.0 != 0 && blocked.1.contains("暂停") && !blocked.1.contains("TEST deny"),blocked.1)
        let localAudit=try ApprovalDisk(file).inspect(password:pw,worker:worker)
        let records=localAudit.events.filter{$0.channel == .files}
        precondition(records.contains{$0.outcome == .blocked && $0.rowID==updated.id})
        precondition(records.contains{$0.outcome == .denied && $0.rowID==updated.id})
        precondition(records.contains{$0.outcome == .done && $0.rowID==updated.id})
        let logs=String(decoding:try JSONEncoder().encode(records),as:UTF8.self)
        for sensitive in ["restore.bin",".backup","sub/zero",marker.path,info.digest,pw]{precondition(!logs.contains(sensitive))}
        m.managingApprovals=true;m.setPaused(.files,false);m.managingApprovals=false
        print("PASS export pause, audit states and no member names, destination paths, digests or master password in file audit")
        let idx=m.rows.firstIndex{$0.id==pack.id}!
        m.rows[idx].guarded=true
        let hidden=try await run([],"tree")
        precondition(hidden.0==0 && hidden.1.contains("Touch ID") && !hidden.1.contains("restore.bin"),hidden.1)
        for cmd in ["tree","ls","cp"]{
            let res=try await run(cmd=="cp" ? ["-r","--dry-run",uri,dst.path]:[uri],cmd)
            precondition(res.0 != 0 && res.1.contains("TEST deny") && !res.1.contains("restore.bin"),res.1)
        }
        print("PASS ls, tree, status, dry run both ways, skipped files, mixed import, existing directory export, zero bytes, protected listings and preview, link refusal")
        m.lock()
        let lockedSearch=try await run([r.title],"search"),lockedReport=try await run([],"doctor")
        precondition(lockedSearch.0 != 0 && lockedReport.1.contains("已锁定") && !lockedReport.1.contains(r.title))
        let locked=try await run([],"status"),privateList=try await run([],"ls")
        precondition(locked.1.contains("已锁定") && privateList.0 != 0 && !privateList.1.contains("Demo"))
        print("PASS locked status and metadata refusal")
    }
}

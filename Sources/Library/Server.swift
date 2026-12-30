import AppKit
import LocalAuthentication

struct Revision:Codable,Equatable {let title,notes,date:String}
struct ServerInfo:Codable,Equatable {
    var address="",transport="SSH",port=22,environment="生产环境",keyID=""
    static let ports=["SSH":22,"SFTP":22,"RDP":3389,"VNC":5900,"其他":1]
    var terminal:Bool {transport=="SSH" || transport=="SFTP"}
    var host:String {address.contains(":") ? "["+address+"]":address}
    var endpoint:String {host+":"+String(port)}
    var valid:Bool {
        guard Self.ports[transport] != nil,(1...65535).contains(port),!address.utf8.contains(0) else{return false}
        var ip=in6_addr()
        if inet_pton(AF_INET6,address,&ip)==1{return true}
        return address.count<=253 && address.split(separator:".",omittingEmptySubsequences:false).allSatisfy{
            !$0.isEmpty && $0.count<=63 && $0.first != "-" && $0.last != "-" &&
            $0.utf8.allSatisfy{(65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||$0==45||$0==95}
        }
    }
    func command(_ user:String,identity:String?=nil)throws->String {
        guard valid,terminal,user.range(of:"^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,126}$",options:.regularExpression)==user.startIndex..<user.endIndex else{throw Failure.invalid}
        let args:String
        if let identity {
            guard identity.range(of:"^/[A-Za-z0-9/._-]+$",options:.regularExpression)==identity.startIndex..<identity.endIndex else{throw Failure.invalid}
            args=" -o IdentitiesOnly=yes -i "+identity
        }else{args=""}
        let flags=" -o ForwardAgent=no"+args
        if transport=="SSH"{return "/usr/bin/ssh"+flags+" -p "+String(port)+" -l "+user+" "+address}
        return "/usr/bin/sftp"+flags+" -P "+String(port)+" '"+user+"@"+host+"'"
    }
    @MainActor func launch(_ user:String,publicLine:String?)async throws {
        guard valid else{throw Failure.invalid}
        if terminal {
            var identity:String?
            if let publicLine {
                let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pub")
                try Data(publicLine.utf8).write(to:url,options:.withoutOverwriting)
                identity=url.path
                DispatchQueue.main.asyncAfter(deadline:.now()+90){try? FileManager.default.removeItem(at:url)}
            }
            let line=try command(user,identity:identity)
            var error:NSDictionary?
            let script="tell application id \"com.apple.Terminal\"\nactivate\ndo script \""+line+"\"\nend tell"
            guard let apple=NSAppleScript(source:script) else{throw Failure.runtime}
            apple.executeAndReturnError(&error)
            if error != nil {throw Failure.runtime}
        }else if transport=="VNC" {
            guard let url=URL(string:"vnc://"+endpoint),let app=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.ScreenSharing") else{throw Failure.runtime}
            _=try await NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init())
        }else if transport=="RDP" {
            guard let app=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.microsoft.rdc.macos") else{throw Failure.runtime}
            let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".rdp")
            try Data(("full address:s:"+endpoint+"\r\nprompt for credentials:i:1\r\n").utf8).write(to:url,options:.withoutOverwriting)
            DispatchQueue.main.asyncAfter(deadline:.now()+90){try? FileManager.default.removeItem(at:url)}
            _=try await NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init())
        }else{throw Failure.invalid}
    }
}

extension Library {
    @discardableResult func flushNote()->Bool{
        guard var entry=pendingNote else{return true}
        guard opened,draft != nil,!busy,!edgeActive,!quitWaiting,saveRun?.recovering != true else{return false}
        if entry.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            entry.title="未命名笔记"
        }
        if stale && !entry.id.isEmpty && !rows.contains(where:{$0.id==entry.id}){entry.id=""}
        let previous=problem
        problem=""
        submit("edit",row:entry,name:nil,complete:nil,keepEditor:true)
        guard problem.isEmpty else{return false}
        if !previous.isEmpty {problem=previous}
        pendingNote=nil
        return true
    }
    func approveAction(_ reason:String)async->Bool {
        guard opened,!busy,!edgeActive,!quitWaiting,draft==nil else{return false}
        refreshLid()
        let token=session,revision=authRevision
        let ctx=LAContext();ctx.localizedFallbackTitle=""
        edgeActive=true;edgeContext=ctx
        defer{ctx.invalidate();if session==token{edgeActive=false;edgeContext=nil}}
        if offersPIN {
            let request=TouchRequest(title:"验证本机 PIN",symbol:approvalIcon,subject:reason,
                notice:"仅用于当前操作。")
            let result=await reviewWithTouch(request)
            return result == .once && currentAuth(revision) && session==token && opened && !busy && draft==nil
        }
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .touchID,
              (try? await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,localizedReason:reason))==true,
              currentAuth(revision),session==token,opened,!busy,draft==nil else{return false}
        return true
    }
    func connect(_ row:Row)async{
        guard replicaReady else{problem=syncRestriction;return}
        guard let s=row.server,s.valid,row.isServer,!row.bin,!row.expired,!savingChanges,!stale,
              let file,let bytes,selected==row,let user=BrowserPolicy.account(row,rows) else{return}
        let token=session
        var key:Row?,publicLine:String?
        if s.terminal {
            guard (try? s.command(user)) != nil else{problem="请检查 SSH 用户名、地址和端口。";return}
            if !s.keyID.isEmpty {
                guard let found=rows.first(where:{$0.id==s.keyID && $0.kind=="SSH 密钥" && !$0.bin && !$0.expired}),
                      let rule=found.tool,rule.issue(found,others:rows)==nil,let info=found.sshInfo else{problem="请在关联的 SSH 密钥中开启并配置 ssh-agent 授权。";return}
                key=found;publicLine=info.publicLine
            }
        }
        var result=AuditResult.denied
        if let key{
            await loadApprovals()
            guard token==session,opened,selected==row,!managingApprovals,!busy,!savingChanges,!stale,self.bytes==bytes else{return}
            if paused(.agent){
                audit(.agent,.blocked,"已暂停加载",rowID:key.id,label:key.tool?.alias ?? "",source:"Cove · "+s.transport,token:token)
                problem="授权中心已暂停向 ssh-agent 加载密钥。";return
            }
        }
        defer{if let key{audit(.agent,result,"加载到代理 · 5 分钟",rowID:key.id,label:key.tool?.alias ?? "",source:"Cove · "+s.transport,token:token)}}
        guard !edgeActive,!busy,!savingChanges,!stale,opened,!managingApprovals,!managingBackups else{return}
        var fields=[TouchRequest.Field("network","目标主机",s.endpoint),
                    TouchRequest.Field("person.crop.circle","登录账号",Caller.safe(user)),
                    TouchRequest.Field("lock","密码库",Caller.safe(file.lastPathComponent))]
        if let key{
            fields.append(TouchRequest.Field("key","SSH 密钥",Caller.safe(key.label)))
            fields.append(TouchRequest.Field("number","密钥指纹",KeyInfo(key.secret)?.fingerprint ?? "未知"))
        }
        let request=TouchRequest(title:"连接 "+s.transport+" 服务器",symbol:"server.rack",
            subject:Caller.safe(row.label),badge:Caller.safe(s.environment),fields:fields,
            notice:key==nil ? "如需密码，请在客户端提示时手动粘贴。":"密钥会加入系统 ssh-agent 5 分钟。锁库不会提前移除，期间其他程序也可以请求签名。")
        edgeActive=true
        defer{if token==session{edgeActive=false}}
        guard await reviewWithTouch(request) == .once,replicaReady,session==token,opened,selected==row,!busy,!savingChanges,!stale,
              self.file==file,self.bytes==bytes,(try? Store.readForAccess(file))==bytes,
              BrowserPolicy.account(row,rows)==user,key.map({rows.contains($0)}) ?? true else{return}
        if let key,let rule=key.tool{
            guard !paused(.agent) else{result = .blocked;return}
            let agent=ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
            let ok=await Task.detached{(try? Tools.launch(key,rule,agent:agent,cwd:""))==true}.value
            result=ok ? .done:.failed
            guard session==token,opened,selected==row,!stale,!busy,!savingChanges else{return}
            guard ok else{problem="未能加载密钥，请检查系统 ssh-agent。";return}
            noteAgent(key)
        }
        do{try await s.launch(user,publicLine:publicLine)}
        catch{problem=s.terminal ? "无法调用终端，请检查系统的自动化权限。":s.transport=="RDP" ? "无法打开 Windows App，请检查是否已安装。":"无法打开屏幕共享。"}
    }
}

// Query only fingerprints. A removal passes one public identity on stdin.
// There is no remove-all operation on the shared agent.
enum AgentInventory {
    static var system:String?{ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]}
    private static func run(_ socket:String?,key:KeyInfo?=nil)throws->(Int32,String){
        var info=stat()
        guard let socket,socket.hasPrefix("/"),lstat(socket,&info)==0,
              info.st_mode & S_IFMT == S_IFSOCK,info.st_uid==getuid() || info.st_uid==0 else{throw Failure.invalid}
        let p=Process(),input=Pipe(),output=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/ssh-add")
        p.environment=["SSH_AUTH_SOCK":socket,"PATH":"/usr/bin:/bin","SSH_ASKPASS_REQUIRE":"never","LC_ALL":"C"]
        p.arguments=key==nil ? ["-l","-E","sha256"]:["-d","-"]
        p.standardInput=input;p.standardOutput=output;p.standardError=FileHandle.nullDevice
        try p.run()
        let timeout=DispatchWorkItem{if p.isRunning{p.terminate()}}
        DispatchQueue.global().asyncAfter(deadline:.now()+6,execute:timeout)
        defer{timeout.cancel()}
        if let key{try input.fileHandleForWriting.write(contentsOf:Data((key.publicLine+"\n").utf8))}
        try input.fileHandleForWriting.close()
        let data=output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus,String(decoding:data,as:UTF8.self))
    }
    static func fingerprints(_ socket:String?=system)throws->Set<String>{
        let (code,output)=try run(socket)
        if code==1 && output.contains("no identities"){return []}
        guard code==0 else{throw Failure.invalid}
        return Set(output.split(separator:"\n").compactMap{line in
            let fields=line.split(separator:" ")
            return fields.count>=2 && fields[1].hasPrefix("SHA256:") ? String(fields[1]):nil
        })
    }
    static func remove(_ key:KeyInfo,socket:String?=system)throws{
        guard try fingerprints(socket).contains(key.fingerprint),
              try run(socket,key:key).0==0,
              try !fingerprints(socket).contains(key.fingerprint) else{throw Failure.invalid}
    }
}

extension Library {
    func noteAgent(_ row:Row){
        if let key=KeyInfo(row.secret){agentUntil[key.fingerprint]=ProcessInfo.processInfo.systemUptime+300}
    }
    func agentLabel(_ fingerprint:String,now:TimeInterval=ProcessInfo.processInfo.systemUptime)->String{
        guard let deadline=agentUntil[fingerprint],deadline>now else{return "已加载 · 期限未知"}
        let left=Int(ceil(deadline-now))
        return String(format:"已加载 · 约 %d:%02d",left/60,left%60)
    }
}

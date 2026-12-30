import AppKit
import CryptoKit
import Security

struct ToolRule:Codable,Equatable {
    var alias="",project="",program="",digest=""
    var allowExec:Bool?
    var automaticAliyun:Bool?
    static var aliyunPath:String?{
        ["/opt/homebrew/bin/aliyun","/usr/local/bin/aliyun"].first{FileManager.default.isExecutableFile(atPath:$0)}
    }
    var launcher:String?
    var signatureLabel:String?
    static var commandDirectories:[String]{
        let home=FileManager.default.homeDirectoryForCurrentUser.path
        let path=(ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator:":").map(String.init)
        return path+["/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin","/opt/homebrew/sbin","/usr/sbin","/sbin",home+"/.local/bin",home+"/bin",home+"/.cargo/bin"]
    }
    static func lookup(_ input:String,in directories:[String]=commandDirectories)->String?{
        let name=input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,Caller.safe(name)==name else{return nil}
        let paths:[String]
        if name.hasPrefix("/"){paths=[name]}
        else{
            guard name.range(of:"^[a-zA-Z0-9_][a-zA-Z0-9_+.@-]*$",options:.regularExpression) != nil else{return nil}
            paths=directories.filter{$0.hasPrefix("/")}.map{URL(fileURLWithPath:$0).appendingPathComponent(name).path}
        }
        let fm=FileManager.default
        for path in paths where fm.isExecutableFile(atPath:path){
            let target=URL(fileURLWithPath:path).resolvingSymlinksInPath()
            guard (try? target.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true else{continue}
            guard target.path != Bundle.main.executableURL?.resolvingSymlinksInPath().path,Caller.safe(target.path)==target.path else{return nil}
            return path
        }
        return nil
    }
    static func signature(_ path:String)throws->String{
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath:path) as CFURL,[],&code)==errSecSuccess,let code else{throw Failure.invalid}
        let status=SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSCheckAllArchitectures),nil)
        if status==errSecCSUnsigned{return "未签名 · 仅校验指纹"}
        guard status==errSecSuccess else{throw Failure.invalid}
        var info:CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let fields=info as? [String:Any] else{throw Failure.invalid}
        if let team=fields[kSecCodeInfoTeamIdentifier as String] as? String{return "签名有效 · Team ID "+team}
        if let flags=fields[kSecCodeInfoFlags as String] as? UInt32,flags & 2 != 0{return "临时签名有效 · 无开发者身份"}
        return "签名有效 · 无 Team ID"
    }
    func bindingProgram(_ input:String)throws->Self{
        guard let path=Self.lookup(input) else{throw Failure.invalid}
        let target=URL(fileURLWithPath:path).resolvingSymlinksInPath().path
        var actual=self
        actual.digest=try Self.checksum(target)
        actual.signatureLabel=try Self.signature(target)
        actual.launcher=path==target ? nil:path
        actual.program=target
        actual.automaticAliyun=nil
        return actual
    }
    func resolved(_ cwd:String)throws->Self{
        guard automaticAliyun != true,!digest.isEmpty,
              launcher.map({URL(fileURLWithPath:$0).resolvingSymlinksInPath().path==program}) ?? true,
              try Self.checksum(program)==digest else{throw Failure.invalid}
        _=try Self.signature(program)
        var actual=self
        if project.isEmpty{actual.project=cwd}
        return actual
    }
    static func directAlias(_ name:String)->Bool{
        validAlias(name) && !["run","agent","exec","help"].contains(name) && !VaultCLI.commands.contains(name)
    }
    static func validAlias(_ s:String)->Bool {
        s.range(of:"^[a-z][a-z0-9_-]{0,47}$",options:.regularExpression)==s.startIndex..<s.endIndex
    }
    static func checksum(_ path:String)throws->String {
        let url=URL(fileURLWithPath:path)
        guard path.hasPrefix("/"),url.resolvingSymlinksInPath().path==path,
              try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true,
              FileManager.default.isExecutableFile(atPath:path) else{throw Failure.invalid}
        let file=try FileHandle(forReadingFrom:url);defer{try? file.close()}
        var hash=SHA256()
        while let bytes=try file.read(upToCount:262144),!bytes.isEmpty {hash.update(data:bytes)}
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }
    func issue(_ row:Row,others:[Row],cwd:String?=nil)->String?{
        if row.isKube{
            guard let k=row.kube,alias=="kubectl",allowExec==true,automaticAliyun != true,
                  URL(fileURLWithPath:program).lastPathComponent=="kubectl",
                  !others.contains(where:{!$0.bin && $0.id != row.id && $0.kube?.context==k.context}),
                  project.isEmpty && cwd==nil || (project.hasPrefix("/") && (cwd==nil || project==cwd)),
                  cwd != nil || (try? resolved(project)) != nil else{return "请检查上下文名称、kubectl 绑定和目录。"}
            return nil
        }
        guard alias != "kubectl",Self.validAlias(alias),!others.contains(where:{!$0.bin && $0.id != row.id && $0.tool?.alias==alias}) else{return "别名须唯一，以小写字母开头，只含小写字母、数字、- 或 _，最长 48 位。"}
        if row.kind=="SSH 密钥" && (row.secret.isEmpty || row.secret.utf8.contains(0) || row.secret.uppercased().contains("{REF:")) {return "请填写有效密钥。"}
        if row.kind=="SSH 密钥"{return row.sshInfo==nil ? "请选择有效的 OpenSSH 或 RSA PEM 私钥。":nil}
        guard CommandParsers.lookup(program)?.executable != "kubectl" else{return "请在 Kubernetes 分类中授权 kubectl。"}
        guard row.kind=="API Key" else{return "不支持此类凭据。"}
        if let git=row.api.git,URL(fileURLWithPath:program).lastPathComponent != git.command {
            return "请为 "+git.rawValue+" 模板绑定 "+git.command+"。"
        }
        if let issue=row.api.issue(row,forRun:true){return issue}
        if cwd==nil {
            if automaticAliyun==true{return row.api.provider=="阿里云" ? nil:"请重新选择授权程序。"}
            guard !program.isEmpty,!digest.isEmpty else{return "请选择授权程序。"}
            guard (try? resolved(project)) != nil else{return "程序已变化或签名无效，请核对来源后重新绑定。"}
            if project.isEmpty{return nil}
        }
        guard project.hasPrefix("/"),!project.contains("\n"),!project.contains("\r"),!program.contains("\n"),!program.contains("\r"),
              URL(fileURLWithPath:project).resolvingSymlinksInPath().path==project,
              (try? URL(fileURLWithPath:project).resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true,
              cwd==nil || cwd!.utf8.elementsEqual(project.utf8) else{return "请在绑定的项目根目录调用。"}
        guard !digest.isEmpty,(try? Self.checksum(program))==digest else{return "程序未绑定或已变化，请检查后重新选择。"}
        return nil
    }
}

extension Library {
    func rebind(_ row:Row,to proposed:ToolRule)async{
        guard canMerge,!stale,managingApprovals,let rule=row.tool,let file,approvalError.isEmpty,
              approvalsLoaded,activeRow(row.id)==row,(row.kind=="API Key" || row.isKube),let bytes else{return}
        let token=session
        guard await approveAction("为 "+rule.alias+" 更新程序绑定，原程序的审批将失效"),
              canMerge,!stale,token==session,managingApprovals,activeRow(row.id)==row else{return}
        let checked=await Task.detached(priority:.userInitiated){()->Bool in
            (try? rule.replacement())==proposed && (try? Store.readForAccess(file))==bytes
        }.value
        guard checked,canMerge,!stale,session==token,managingApprovals,activeRow(row.id)==row,approvalError.isEmpty else{
            if session==token{problem="程序或密码库已变化，未更新绑定。"}
            return
        }
        var entry=row;entry.tool=proposed
        perform("edit",row:entry){ok in
            self.audit(.control,ok ? .done:.failed,"复核后更新程序绑定",rowID:row.id,label:rule.alias,token:token)
        }
    }
}
extension ToolRule{
    func replacement()throws->ToolRule{
        let path=automaticAliyun==true ? (Self.aliyunPath ?? ""):launcher ?? program
        guard path.hasPrefix("/") else{throw Failure.invalid}
        return try bindingProgram(path)
    }
}

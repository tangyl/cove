import Foundation
import CryptoKit
import Security

// This descriptor contains public connection data only. The CLI never gets
// a token or private key in its grant, argv, environment or a temporary file.
struct KubeLaunch:Codable {
    let config:Data
    let manifestHash:Data?
    let filenameIndex:Int?
    init(_ plan:KubePlan,ticket:UUID,helper:String)throws{
        let k=plan.profile
        let plugin:[String:Any]=["command":helper,"args":["--cove-kube-exec",ticket.uuidString],
            "interactiveMode":"Never","provideClusterInfo":true,"apiVersion":KubePlan.version]
        let cluster=["server":k.server,"certificate-authority-data":k.ca]
        let context=["cluster":k.cluster,"user":k.identity,"namespace":k.namespace]
        let doc:[String:Any]=["kind":"Config","apiVersion":"v1","current-context":k.context,
            "clusters":[["name":k.cluster,"cluster":cluster]],"contexts":[["name":k.context,"context":context]],
            "users":[["name":k.identity,"user":["exec":plugin]]]]
        config=try JSONSerialization.data(withJSONObject:doc,options:.withoutEscapingSlashes)
        manifestHash=plan.manifestHash;filenameIndex=plan.call.filenameIndex
    }

    // Single-read anonymous pipes survive execve. Non-blocking writes fail
    // closed if the kernel cannot hold the complete snapshot before exec.
    static func descriptor(_ bytes:Data)throws->Int32{
        var fds=[Int32](repeating:-1,count:2)
        guard pipe(&fds)==0 else{throw Failure.runtime}
        defer{close(fds[1])}
        guard fds[0]>2,fcntl(fds[1],F_SETFL,O_NONBLOCK)==0,
              bytes.withUnsafeBytes({write(fds[1],$0.baseAddress,bytes.count)})==bytes.count,
              fcntl(fds[0],F_SETFD,0)==0 else{close(fds[0]);throw Failure.invalid}
        return fds[0]
    }
    func parameters(_ original:[String],cwd:String)throws->[String]{
        var args=original
        if let expected=manifestHash{
            guard let op=KubeInvocation(args),let path=op.manifest,let i=filenameIndex,i==op.filenameIndex else{throw Failure.invalid}
            let bytes=try KubePlan.manifest(path,cwd:cwd)
            guard Data(SHA256.hash(data:bytes))==expected else{throw Failure.conflict}
            let fd=try Self.descriptor(bytes)
            defer{close(fd)}
            guard dup2(fd,STDIN_FILENO)==STDIN_FILENO else{throw Failure.invalid}
            let word=args[i]
            args[i]=word.contains("=") ? String(word.prefix(while:{$0 != "="}))+"=-":"-"
        }
        return ["--kubeconfig=/dev/fd/"+String(try Self.descriptor(config))]+args
    }
}

struct KubePlan {
    static let version="client.authentication.k8s.io/v1"
    let profile:KubeProfile,call:KubeInvocation
    let program,digest:String
    var manifestHash:Data?
    var aws:Row?
    init(row:Row,rule:ToolRule,args:[String],others:[Row])throws{
        guard let k=row.kube,!k.unavailable,let invocation=KubeInvocation(args),
              invocation.context==nil || invocation.context==k.context,
              rule.alias=="kubectl",rule.allowExec==true,URL(fileURLWithPath:rule.program).lastPathComponent=="kubectl"
              else{throw BindingIssue(KubeInvocation.hint)}
        profile=k;call=invocation;program=rule.program;digest=rule.digest
        if let path=invocation.manifest{
            guard let bytes=try? Self.manifest(path,cwd:rule.project) else{throw BindingIssue("apply 仅支持单个本地普通文件，最大 15 KiB。")}
            manifestHash=Data(SHA256.hash(data:bytes))
        }
        if let eks=k.eks {
            guard let id=eks.credentialID,var identity=others.first(where:{$0.id==id && !$0.bin && $0.kind=="API Key"}),
                  identity.api.provider=="AWS",!identity.credentialExpired,let source=identity.tool,source.allowExec==true,
                  let bound=try? source.resolved(rule.project),URL(fileURLWithPath:bound.program).lastPathComponent=="aws",
                  bound.issue(identity,others:others,cwd:rule.project)==nil else{throw BindingIssue("请先关联已验证、允许在此目录使用的 AWS 凭据。")}
            identity.tool=bound;aws=identity
        }
    }
    static func manifest(_ path:String,cwd:String)throws->Data{
        let url=URL(fileURLWithPath:path,relativeTo:URL(fileURLWithPath:cwd,isDirectory:true)).standardizedFileURL
        return try KubeImport.readFile(url,limit:15*1024)
    }
    func accepts(_ info:Data)->Bool{
        guard let doc=try? JSONSerialization.jsonObject(with:info) as? [String:Any],
              doc["kind"] as? String=="ExecCredential",doc["apiVersion"] as? String==Self.version,
              let spec=doc["spec"] as? [String:Any],let c=spec["cluster"] as? [String:Any],
              c["server"] as? String==profile.server,(c["certificate-authority-data"] as? String ?? "")==profile.ca,
              (c["insecure-skip-tls-verify"] as? Bool) != true,c["proxy-url"]==nil,c["tls-server-name"]==nil else{return false}
        return true
    }
    private func eksStatus(_ eks:KubeProfile.EKS)throws->[String:String]{
        guard let aws,!aws.credentialExpired,let rule=aws.tool,try rule.resolved(rule.project)==rule else{throw Failure.invalid}
        let p=Process(),pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:rule.program)
        p.arguments=["eks","get-token","--cluster-name",eks.name,"--region",eks.region,"--output","json"]
        var env=AWSParser().environment(for:[])
        env["PATH"]="/usr/bin:/bin";env["HOME"]="/var/empty"
        for field in aws.api.items(aws){env[field.name]=field.value}
        p.currentDirectoryURL=URL(fileURLWithPath:"/var/empty")
        p.environment=env;p.standardInput=FileHandle.nullDevice;p.standardOutput=pipe;p.standardError=FileHandle.nullDevice
        try p.run()
        let cancel=DispatchWorkItem{if p.isRunning{p.terminate()}}
        DispatchQueue.global().asyncAfter(deadline:.now()+15,execute:cancel)
        defer{cancel.cancel()}
        let raw=pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus==0,raw.count<32000,
              let doc=try JSONSerialization.jsonObject(with:raw) as? [String:Any],doc["kind"] as? String=="ExecCredential",
              let s=doc["status"] as? [String:String],let token=s["token"],token.hasPrefix("k8s-aws-v1."),
              let expires=s["expirationTimestamp"],let end=ISO8601DateFormatter().date(from:expires),end>Date() else{throw Failure.invalid}
        return ["token":token,"expirationTimestamp":expires]
    }
    func credential()throws->Data{
        guard !profile.unavailable else{throw Failure.invalid}
        var status=[String:String]()
        if let eks=profile.eks{status=try eksStatus(eks)}
        else if let token=profile.token{status["token"]=token}
        else{status["clientCertificateData"]=profile.certificate;status["clientKeyData"]=profile.privateKey}
        if let end=profile.expires{status["expirationTimestamp"]=ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(end)))}
        return try JSONSerialization.data(withJSONObject:["kind":"ExecCredential","apiVersion":Self.version,"status":status],options:.withoutEscapingSlashes)
    }
}

// A ticket is not a bearer capability. The other end must be the same signed
// helper, launched by the original CLI PID *after* it became pinned kubectl.
final class KubeTickets:@unchecked Sendable {
    static let shared=KubeTickets()
    private struct Ticket{
        let caller:Caller.ProcessInfo,plan:KubePlan,until:TimeInterval
    }
    private var items=[UUID:Ticket]()
    private let lock=NSLock()
    func discard(_ key:UUID){lock.lock();items[key]=nil;lock.unlock()}
    func issue(_ plan:KubePlan,for peer:Caller.ProcessInfo)->UUID{
        let key=UUID()
        lock.lock();items[key]=Ticket(caller:peer,plan:plan,until:ProcessInfo.processInfo.systemUptime+20);lock.unlock()
        DispatchQueue.global().asyncAfter(deadline:.now()+20){self.discard(key)}
        return key
    }
    // Verify the running code, not just the current bytes at the pathname.
    private func running(_ parent:Caller.ProcessInfo)->Bool{
        var guest:SecCode?,disk:SecStaticCode?,info:CFDictionary?
        let attributes=[kSecGuestAttributePid as String:parent.pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil,attributes,[],&guest)==errSecSuccess,let guest,
              SecCodeCheckValidity(guest,[],nil)==errSecSuccess,let hash=LocalLink.hash(guest),
              SecStaticCodeCreateWithPath(URL(fileURLWithPath:parent.path) as CFURL,[],&disk)==errSecSuccess,let disk,
              SecCodeCopySigningInformation(disk,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let expected=(info as? [String:Any])?[kSecCodeInfoUnique as String] as? Data else{return false}
        return hash==expected
    }
    private func claim(_ key:UUID,from handle:FileHandle,info:Data)throws->KubePlan{
        try LocalLink.verify(handle.fileDescriptor)
        guard let caller=Caller(handle),let parent=caller.chain.first else{throw LinkError.refused}
        lock.lock();let item=items[key];lock.unlock()
        guard let item,item.until>ProcessInfo.processInfo.systemUptime,
              parent.pid==item.caller.pid,parent.start==item.caller.start,parent.subsecond==item.caller.subsecond,
              parent.path==item.plan.program,item.plan.accepts(info),running(parent),
              try ToolRule.checksum(parent.path)==item.plan.digest,
              Caller(handle)==caller else{throw LinkError.refused}
        lock.lock();defer{lock.unlock()}
        guard items.removeValue(forKey:key) != nil else{throw LinkError.refused}
        return item.plan
    }
    func respond(_ query:Msg,_ handle:FileHandle){
        do{
            guard let id=query["ticket"].flatMap(UUID.init(uuidString:)),let raw=query["info"] else{throw LinkError.refused}
            guard let peer=Caller(handle) else{throw LinkError.refused}
            let plan=try claim(id,from:handle,info:Data(raw.utf8))
            let data=try plan.credential()
            guard Caller(handle)==peer,LocalLink.waiting(handle) else{throw LinkError.refused}
            try PipeIO.send(["credential":data.base64EncodedString()],handle)
        }catch{try? PipeIO.send(["error":"本次 kubectl 身份验证已拒绝。"],handle)}
    }
    static func helper(_ key:String,socketURL:URL=LocalLink.file)->Never{
        do{
            var st=stat()
            guard UUID(uuidString:key) != nil,fstat(STDOUT_FILENO,&st)==0,st.st_mode&S_IFMT==S_IFIFO,
                  let info=ProcessInfo.processInfo.environment["KUBERNETES_EXEC_INFO"],info.utf8.count<20000 else{throw LinkError.refused}
            let h=try LocalLink.link(socketURL)
            try PipeIO.send(["origin":"cove-kube","ticket":key,"info":info],h)
            guard let text=try PipeIO.read(h,limit:65536)["credential"],let data=Data(base64Encoded:text) else{throw LinkError.refused}
            try FileHandle.standardOutput.write(contentsOf:data);exit(0)
        }catch{exit(1)}
    }
}

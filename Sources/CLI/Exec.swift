import AppKit
import CryptoKit

// The signed CLI becomes the approved program. No shell, shell expansion, or credential file.
struct ExecCommand:Codable,Equatable {
    let alias:String
    let argv:[String]
    static func expand(_ args:[String],_ mapping:Msg)->[String]?{
        guard let first=args.first else{return nil}
        let alias=URL(fileURLWithPath:first).lastPathComponent
        guard ToolRule.validAlias(alias) else{return nil}
        switch mapping["mode"]{
        case "exec":
            guard let name=mapping["program"],!name.isEmpty else{return nil}
            return ["cove","exec",alias,"--",name]+args.dropFirst()
        case "run","agent":
            return args.count==1 ? ["cove",mapping["mode"]!,alias]:nil
        default:return nil
        }
    }
    static func parse(_ args:[String])->Self? {
        guard args.count>=5,args[1]=="exec",ToolRule.validAlias(args[2]),args[3]=="--",!args[4].isEmpty else{return nil}
        return Self(alias:args[2],argv:Array(args.dropFirst(4)))
    }
    func encoded()throws->String{
        let data=try JSONEncoder().encode(argv)
        guard data.count<=20000 else{throw Failure.invalid}
        return data.base64EncodedString()
    }
    init(alias:String,argv:[String]){self.alias=alias;self.argv=argv}
    init?(request:Msg){
        guard request["action"]=="exec",let alias=request["alias"],ToolRule.validAlias(alias),
              let raw=request["argv"],let data=Data(base64Encoded:raw),data.count<=20000,
              let argv=try? JSONDecoder().decode([String].self,from:data),!argv.isEmpty else{return nil}
        self.init(alias:alias,argv:argv)
    }
    var display:String {
        argv.map{String(reflecting:$0)}.joined(separator:" ")
    }
    func matches(_ program:String)->Bool{
        guard let name=argv.first,!name.isEmpty else{return false}
        if name.hasPrefix("/") {return URL(fileURLWithPath:name).resolvingSymlinksInPath().path.utf8.elementsEqual(program.utf8)}
        return !name.contains("/") && name.utf8.elementsEqual(URL(fileURLWithPath:program).lastPathComponent.utf8)
    }
    private static let blocked=CharacterSet.controlCharacters.union(.illegalCharacters).union(CharacterSet(charactersIn:"\u{2028}\u{2029}\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
    static func displayable(_ word:String)->Bool{word.rangeOfCharacter(from:blocked)==nil}
    func issue(_ row:Row,_ rule:ToolRule)->String?{
        guard (row.kind=="API Key" || row.isKube),rule.allowExec==true,alias==rule.alias else{return "请先在这条凭据中单独开启 cove exec 授权。"}
        guard matches(rule.program) || (rule.launcher.map{matches($0)} ?? false) else{return "程序不匹配。请使用绑定程序的名称或绝对路径。"}
        guard (argv+[rule.program,rule.project]).allSatisfy(Self.displayable) else{return "参数或路径中有无法安全显示的字符。"}
        let parser=CommandParsers.lookup(rule.program)
        if let provider=parser?.requiredProvider,(row.isKube ? row.kind:row.api.provider) != provider{return "请绑定"+provider+"凭据模板。"}
        if CommandParsers.access(rule,op:"exec",args:Array(argv.dropFirst()),host:row.api.configuredGitHost) == .deny{return CommandAccess.deny.label}
        return nil
    }
    @MainActor static func attach(_ review:String,to alert:NSAlert){
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:530,height:215))
        scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder
        let view=NSTextView(frame:scroll.contentView.bounds)
        view.isEditable=false;view.isSelectable=true;view.isRichText=false;view.isVerticallyResizable=true
        view.textContainer?.widthTracksTextView=true;view.autoresizingMask=[.width]
        view.textContainerInset=NSSize(width:6,height:6)
        view.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        view.string=review;scroll.documentView=view;alert.accessoryView=scroll
        alert.window.sharingType = .none
    }
}

struct ExecGrant:Codable {
    let project,program,digest:String
    let launcher:String?
    let deadline:TimeInterval
    private(set) var environment:[String:String]
    let arguments:[String]
    private(set) var kubeLaunch:KubeLaunch?
    init(_ command:ExecCommand,_ row:Row,_ rule:ToolRule,cwd:String)throws{
        guard !row.bin,!row.credentialExpired,row.tool==rule,rule.issue(row,others:[],cwd:cwd)==nil,command.issue(row,rule)==nil else{throw Failure.invalid}
        project=rule.project;program=rule.program;digest=rule.digest;launcher=rule.launcher
        arguments=command.argv
        deadline=min(Date().timeIntervalSince1970+15,Double(row.credential?.expires ?? Int.max))
        var env=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin","LANG":"en_US.UTF-8"]
        if let parser=CommandParsers.lookup(program){
            env.merge(parser.environment(for:Array(arguments.dropFirst()))){current,_ in current}
        }
        if row.api.provider=="阿里云"{
            env["ALIBABA_CLOUD_IGNORE_PROFILE"]="TRUE"
            env["ALIBABA_CLOUD_CLI_TELEMETRY_DISABLE"]="1"
        }
        for item in (row.isKube ? []:row.api.items(row)){
            guard env.updateValue(item.value,forKey:item.name)==nil else{throw Failure.invalid}
        }
        environment=env
    }
    // Monitor the already authenticated peer. Its PID survives execve.
    mutating func deliver(to socket:FileHandle,kube:KubePlan?=nil)throws{
        var pid:pid_t=0,n=socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(socket.fileDescriptor,SOL_LOCAL,LOCAL_PEERPID,&pid,&n)==0,pid>1 else{throw LinkError.refused}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("CoveExec-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let watch=DispatchSource.makeProcessSource(identifier:pid,eventMask:.exit,queue:.global(qos:.utility))
        watch.setEventHandler{watch.cancel()}
        watch.setCancelHandler{try? FileManager.default.removeItem(at:dir)}
        watch.resume()
        environment["HOME"]=dir.path
        var ticket:UUID?
        do{
            if let kube{
                guard let peer=Caller(socket)?.peer,let helper=Bundle.main.executableURL?.path,
                      peer.pid==pid,kube.program==program,kube.digest==digest else{throw Failure.invalid}
                let id=KubeTickets.shared.issue(kube,for:peer);ticket=id
                environment["KUBECTL_KUBERC"]="false"
                environment["KUBERC"]="off"
                kubeLaunch=try KubeLaunch(kube,ticket:id,helper:helper)
            }
            try PipeIO.send(response(),socket)
        }catch{if let ticket{KubeTickets.shared.discard(ticket)};watch.cancel();throw error}
    }
    private func response()throws->Msg {
        let raw=try JSONEncoder().encode(self)
        guard raw.count<=48000 else{throw Failure.invalid}
        return ["execGrant":raw.base64EncodedString()]
    }
    static func receive(_ msg:Msg)throws->Self{
        guard let payload=msg["execGrant"],let data=Data(base64Encoded:payload) else{throw Failure.invalid}
        return try JSONDecoder().decode(Self.self,from:data)
    }
    func replaceProcess(_ command:ExecCommand)throws->Never{
        let cwd=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        guard project.utf8.elementsEqual(cwd.utf8),
              launcher.map({URL(fileURLWithPath:$0).resolvingSymlinksInPath().path==program}) ?? true,
              command.matches(program) || (launcher.map{command.matches($0)} ?? false),
              arguments.elementsEqual(command.argv,by:{$0.utf8.elementsEqual($1.utf8)}),
              try ToolRule.checksum(program)==digest,Date().timeIntervalSince1970<deadline else{throw Failure.invalid}
        let original=Array(arguments.dropFirst())
        guard (URL(fileURLWithPath:program).lastPathComponent=="kubectl") == (kubeLaunch != nil) else{throw Failure.invalid}
        let actual=try kubeLaunch?.parameters(original,cwd:cwd) ?? original
        let args=([program]+actual).map{strdup($0)}+[nil]
        let env=environment.map{strdup($0.key+"="+$0.value)}+[nil]
        defer{args.forEach{free($0)};env.forEach{free($0)}}
        guard !args.dropLast().contains(where:{$0==nil}),!env.dropLast().contains(where:{$0==nil}) else{throw Failure.runtime}
        signal(SIGPIPE,SIG_DFL)
        _=execve(program,args,env)
        throw Failure.runtime
    }
}

extension Tools {
    static func reviewedReply(_ socket:FileHandle)throws->Msg{
        let initial=try PipeIO.read(socket,limit:65536)
        if let review=initial["review"]{
            // Only a signed server waiting on a CLI approval can request an
            // indefinite wait. EOF still ends the read if the app exits.
            let seconds=initial["wait"]=="caller" ? 0:Int(TouchRequest.timeout)+60
            var tv=timeval(tv_sec:seconds,tv_usec:0)
            guard setsockopt(socket.fileDescriptor,SOL_SOCKET,SO_RCVTIMEO,&tv,socklen_t(MemoryLayout.size(ofValue:tv)))==0 else{throw LinkError.closed}
            let waiting=initial["wait"]=="caller" ? "Cove · "+ToolGuide.wait+"\n":""
            let decision=initial["decision"] ?? "等待本机批准"
            FileHandle.standardError.write(Data(("Cove · "+decision+"\n"+review+"\n"+waiting).utf8))
            return try PipeIO.read(socket,limit:65536)
        }
        return initial
    }
    static func execCLI(_ command:ExecCommand,socketURL:URL=LocalLink.file,shortcut:String="no")->Never{
        func fail(_ text:String,_ code:Int32=1)->Never{
            FileHandle.standardError.write(Data(("Cove · "+text+"\n").utf8));exit(code)
        }
        guard let argv=try? command.encoded() else{fail("参数列表过长。",2)}
        do{
            let socket=try LocalLink.link(socketURL)
            let cwd=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
            try PipeIO.send(["origin":"cove-cli","action":"exec","alias":command.alias,"cwd":cwd,"argv":argv,"shortcut":shortcut],socket)
            let result=try reviewedReply(socket)
            try socket.close()
            if let error=result["error"]{fail(error)}
            do{try ExecGrant.receive(result).replaceProcess(command)}
            catch{fail("程序、目录或授权状态已变化，或程序无法启动。",126)}
        }catch{fail("请先打开并解锁 Cove，再重试。")}
    }
}

extension ToolRule {
    func exampleCommand(_ row:Row)->String{
        if Self.directAlias(alias) {
            return "cove "+alias+cliExampleSuffix
        }
        if row.kind=="SSH 密钥" {return "cove agent "+alias}
        guard allowExec==true else{return "cove run "+alias}
        let name=automaticAliyun==true ? "aliyun":URL(fileURLWithPath:program).lastPathComponent
        let quoted="'"+name.replacingOccurrences(of:"'",with:"'\\''")+"'"
        let safeName=name.range(of:"^[a-zA-Z0-9._-]+$",options:.regularExpression)==name.startIndex..<name.endIndex ? name:quoted
        return "cove exec "+alias+" -- "+safeName+cliExampleSuffix
    }
}

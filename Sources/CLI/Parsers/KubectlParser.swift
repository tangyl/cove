import Foundation

// Positive grammar. Unknown flags can affect transport, impersonation,
// configuration, local files, logging or discovery. They must fail closed.
struct KubeInvocation {
    let context,namespace:String?
    let verb:String
    let access:CommandAccess
    let manifest:String?
    let filenameIndex:Int?
    let allNamespaces:Bool
    static let verbs:Set<String>=["get","describe","logs","exec","port-forward","apply","patch","scale","delete","rollout","top","version","cluster-info","api-resources","api-versions"]
    static let resources=Set("pod pods po node nodes no namespace namespaces ns deployment deployments deploy service services svc ingress ingresses ing job jobs cronjob cronjobs cj statefulset statefulsets sts daemonset daemonsets ds replicaset replicasets rs event events ev configmap configmaps cm persistentvolume persistentvolumes pv persistentvolumeclaim persistentvolumeclaims pvc endpoints ep horizontalpodautoscaler horizontalpodautoscalers hpa networkpolicy networkpolicies netpol serviceaccount serviceaccounts sa".split(separator:" ").map(String.init))
    static let reusable=Set(["pod","pods","po","node","nodes","no"])
    static let hint="kubectl 已拒绝。仅允许受支持的操作和参数，禁止读取 Secret、导出配置、插件、替换身份或修改连接。参见 cove kubectl --help。"
    var warning:String{
        switch verb{
        case "delete":return "删除资源可能导致服务中断或数据丢失。"
        case "exec","port-forward":return "允许访问容器或内部服务，可能接触集群内的机密。"
        case "apply","patch","scale","rollout":return "可能更改工作负载及其访问权限。"
        default:return "调用方能读取 kubectl 的全部输出。"
        }
    }
    private static func safeName(_ value:String)->Bool{
        value.range(of:"^[A-Za-z0-9][A-Za-z0-9_.-]*$",options:.regularExpression)==value.startIndex..<value.endIndex
    }
    init?(_ args:[String]){
        guard args.allSatisfy({!$0.isEmpty && ExecCommand.displayable($0) && Caller.safe($0)==$0}) else{return nil}
        var fileIndex:Int?,ctx:String?,ns:String?,cmd:String?,file:String?,all=false,positions=[String](),seen=Set<String>()
        var i=0,remote=false,canRemember=true
        while i<args.count {
            let word=args[i];i+=1
            if word=="--"{
                guard cmd=="exec",i<args.count,!positions.isEmpty else{return nil}
                remote=true;break
            }
            if !word.hasPrefix("-"){
                if cmd==nil{guard Self.verbs.contains(word) else{return nil};cmd=word}
                else{positions.append(word)}
                continue
            }
            let parts=word.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            let key=String(parts[0])
            guard seen.insert(key).inserted else{return nil}
            if ["-A","--all-namespaces","--all","--no-headers","--show-labels","-w","--watch","-f","--follow","-p","--previous","-i","-t","-it","-ti","--stdin","--tty","--timestamps","--all-containers","--server-side","--force","--wait"].contains(key) && !(key=="-f" && cmd=="apply") && !(key=="-p" && cmd=="patch"){
                guard parts.count==1 else{return nil}
                switch key{
                case "-A","--all-namespaces":guard !all,ns==nil else{return nil};all=true
                case "--no-headers","--show-labels","-w","--watch":guard cmd=="get" else{return nil}
                case "-f","--follow","-p","--previous","--timestamps","--all-containers":guard cmd=="logs" else{return nil}
                case "--server-side":guard cmd=="apply" else{return nil}
                case "--all","--wait","--force":guard cmd=="delete" else{return nil}
                default:guard cmd=="exec" else{return nil}
                }
                continue
            }
            let value:String
            if parts.count==2{value=String(parts[1])}
            else{guard i<args.count else{return nil};value=args[i];i+=1}
            guard !value.isEmpty,!value.hasPrefix("-") else{return nil}
            switch key{
            case "--context":guard ctx==nil,KubeProfile.label(value) else{return nil};ctx=value
            case "-n","--namespace":guard ns==nil,!all,KubeProfile.validNamespace(value) else{return nil};ns=value
            case "--request-timeout":guard value.range(of:"^[0-9]+(ms|s|m)?$",options:.regularExpression) != nil else{return nil}
            case "-o","--output":guard cmd=="get",["json","yaml","wide","name"].contains(value) else{return nil}
            case "-l","--selector","--field-selector":guard ["get","describe","delete","logs","top"].contains(cmd) else{return nil}
            case "-c","--container":guard ["logs","exec"].contains(cmd) else{return nil}
            case "--tail","--since","--limit-bytes":guard cmd=="logs" else{return nil}
            case "--type","--patch","-p":guard cmd=="patch" else{return nil}
            case "--replicas":guard cmd=="scale",Int(value) != nil else{return nil}
            case "--dry-run":guard ["apply","patch","delete","scale"].contains(cmd),["server","client"].contains(value) else{return nil}
            case "-f","--filename":
                guard cmd=="apply",file==nil,!value.contains("://"),!value.contains(","),!value.hasPrefix("/dev/") else{return nil}
                file=value;fileIndex=i-1
            default:return nil
            }
        }
        guard let cmd else{return nil}
        if all && !["get","top","describe"].contains(cmd){return nil}
        if ["logs","exec","port-forward"].contains(cmd){
            guard let target=positions.first else{return nil}
            let pair=target.components(separatedBy:"/")
            guard pair.count<=2,pair.allSatisfy({Self.safeName($0)}),
                  pair.count==1 || ["pod","pods","po","deployment","deploy","statefulset","sts","job","service","svc","daemonset","ds","replicaset","rs"].contains(pair[0]) else{return nil}
        }
        switch cmd {
        case "apply":guard positions.isEmpty,file != nil else{return nil}
        case "exec":guard remote,positions.count==1 else{return nil}
        case "logs":guard positions.count==1 else{return nil}
        case "port-forward":guard positions.count>=2 else{return nil}
        case "version","cluster-info","api-resources","api-versions":guard positions.isEmpty else{return nil}
        default:
            if cmd=="rollout"{
                guard let action=positions.first,["restart","status","history","undo","pause","resume"].contains(action) else{return nil}
                positions.removeFirst()
            }
            guard let first=positions.first else{return nil}
            // Reject selectors for multiple resource types, group-qualified
            // resources and mixed resource/name arguments after the first.
            let ref=first.components(separatedBy:"/")
            guard ref.count<=2,ref.allSatisfy(Self.safeName),Self.resources.contains(ref[0]),
                  positions.dropFirst().allSatisfy({Self.safeName($0)}) else{return nil}
            canRemember=Self.reusable.contains(ref[0])
        }
        context=ctx;namespace=ns;verb=cmd;manifest=file;filenameIndex=fileIndex;allNamespaces=all
        access=cmd=="get" && canRemember ? .remember:.once
    }
}

struct KubectlParser:CommandParser {
    let executable="kubectl",revision=1
    var auditCommands:Set<String>{KubeInvocation.verbs}
    var requiredProvider:String?{"Kubernetes"}
    func blocks(_ args:CommandArguments)->Bool{KubeInvocation(args.words)==nil}
    func parse(_ args:[String],host:String?=nil)->CommandAccess{KubeInvocation(args)?.access ?? .deny}
    func auditArguments(_ args:[String])->[String]{
        guard let op=KubeInvocation(args) else{return ["hidden"]}
        return [op.verb]+Array(repeating:"hidden",count:max(0,args.count-1))
    }
}

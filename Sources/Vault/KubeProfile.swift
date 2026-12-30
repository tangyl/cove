import Foundation
import CryptoKit

struct KubeProfile:Codable,Equatable {
    struct EKS:Codable,Equatable {
        let name,region:String
        var credentialID:String?
    }
    var context,cluster,identity,namespace,server,ca:String
    var preferred:Bool
    var token,certificate,privateKey:String?
    var expires,starts:Int?
    var eks:EKS?
    var method:String{eks != nil ? "AWS EKS · 短期令牌":token != nil ? "Bearer Token":"客户端证书"}
    var example:String{"cove kubectl --context "+Caller.quote(context)+" get pods"}
    var payload:String?{
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap{String(data:$0,encoding:.utf8)}
    }
    static func label(_ value:String)->Bool{
        value.range(of:"^[A-Za-z0-9_@][A-Za-z0-9_.:@/+~-]{0,511}$",options:.regularExpression)==value.startIndex..<value.endIndex
    }
    static func validNamespace(_ value:String)->Bool{
        value.range(of:"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$",options:.regularExpression)==value.startIndex..<value.endIndex
    }
    var valid:Bool{
        guard [context,cluster,identity].allSatisfy(Self.label),Self.validNamespace(namespace),
              server.hasPrefix("https://"),let url=URLComponents(string:server),url.host?.isEmpty==false,
              url.user==nil,url.password==nil,url.query==nil,url.fragment==nil,
              server.range(of:"^https://[A-Za-z0-9.:\\[\\]-]+(/[A-Za-z0-9_./~-]*)?$",options:.regularExpression)==server.startIndex..<server.endIndex,
              !url.path.split(separator:"/").contains(where:{$0==".." || $0=="."}),
              ca.utf8.count<12000,Data(base64Encoded:ca) != nil,(payload?.utf8.count ?? Int.max)<30000 else{return false}
        if let eks{
            return token==nil && certificate==nil && privateKey==nil && !ca.isEmpty &&
                (url.host?.hasSuffix(".eks.amazonaws.com")==true || url.host?.hasSuffix(".eks.amazonaws.com.cn")==true || url.host?.hasSuffix(".eks.api.aws")==true) &&
                eks.name.range(of:"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$",options:.regularExpression)==eks.name.startIndex..<eks.name.endIndex &&
                eks.region.range(of:"^[a-z]{2}(-[a-z]+){1,3}-[0-9]+$",options:.regularExpression)==eks.region.startIndex..<eks.region.endIndex
        }
        if let token{return certificate==nil && privateKey==nil && token.range(of:"^[A-Za-z0-9._~+/=-]{1,16384}$",options:.regularExpression)==token.startIndex..<token.endIndex}
        return certificate?.hasPrefix("-----BEGIN CERTIFICATE-----")==true && privateKey?.hasPrefix("-----BEGIN PRIVATE KEY-----")==true && expires != nil && starts != nil
    }
    var unavailable:Bool{
        let now=Int(Date().timeIntervalSince1970)
        return (expires ?? Int.max)<=now || (starts ?? 0)>now
    }
    var warning:String?{
        if (starts ?? 0)>Int(Date().timeIntervalSince1970){return "凭据尚未生效"}
        return Credential(expires:expires).reminder()
    }
    func sameSource(_ other:Self)->Bool{
        var k=other;k.preferred=preferred;k.eks?.credentialID=eks?.credentialID
        return k==self
    }
    static func select(_ rows:[Row],alias:String,words:[String])throws->Row{
        if alias != "kubectl"{
            let matches=rows.filter{!$0.bin && !$0.isKube && $0.tool?.alias==alias}
            guard matches.count==1 else{throw BindingIssue("没有唯一、有效的授权。")}
            return matches[0]
        }
        guard words.first=="kubectl",let call=KubeInvocation(Array(words.dropFirst())) else{throw BindingIssue(KubeInvocation.hint)}
        let all=rows.filter{!$0.bin && $0.isKube}
        let matches=all.filter{row in
            guard let k=row.kube else{return false}
            if let name=call.context{return k.context==name}
            return k.preferred || all.count==1
        }
        guard matches.count==1,let chosen=matches.first,let k=chosen.kube,
              all.filter({$0.kube?.context==k.context}).count==1 else{throw BindingIssue("找不到唯一的 Kubernetes 上下文。请导入配置，或用 --context 明确指定。")}
        guard chosen.tool?.alias=="kubectl" else{throw BindingIssue("请先在此上下文的编辑页启用 kubectl。")}
        return chosen
    }
    static func binding(_ path:String="kubectl")throws->ToolRule{
        let rule=try ToolRule(alias:"kubectl",allowExec:true).bindingProgram(path)
        guard URL(fileURLWithPath:rule.program).lastPathComponent=="kubectl",rule.signatureLabel?.hasPrefix("未签名") != true else{throw Failure.invalid}
        return rule
    }
}
extension Row {
    var isKube:Bool{kind=="Kubernetes"}
    var kube:KubeProfile?{
        guard isKube,let kubePayload,kubePayload.utf8.count<=32000,
              let k=try? JSONDecoder().decode(KubeProfile.self,from:Data(kubePayload.utf8)),k.valid else{return nil}
        return k
    }
}

struct KubeImport:Decodable,Equatable {
    var profiles:[KubeProfile]
    let issues,files:[String]
    static func readFile(_ url:URL,limit:Int=2*1024*1024)throws->Data{
        guard url.isFileURL else{throw Failure.invalid}
        let fd=open(url.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{throw Failure.invalid}
        let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? h.close()}
        var st=stat()
        guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_size>0,st.st_size<=limit,
              let data=try h.read(upToCount:limit+1),data.count==st.st_size else{throw Failure.invalid}
        return data
    }
    static func parse(_ data:Data,worker:URL,contents:[String:Data]=[:])throws->Self{
        guard data.count<=2*1024*1024,contents.count<=32,contents.values.allSatisfy({$0.count<=48000}),
              let plan=try Store.run(Request(op:"parseKube",password:"",blob:data,contents:contents),worker:worker).kubeImport,
              plan.profiles.allSatisfy({$0.valid}) else{throw Failure.invalid}
        return plan
    }
    func changes(existing:[Row],group:String,binding:ToolRule?,updates:Bool=false)throws->[Mutation]{
        var result=[Mutation]()
        let live=existing.filter{$0.isKube && !$0.bin}
        var preferred=live.contains{$0.kube?.preferred==true}
        for var k in profiles{
            guard k.valid else{throw Failure.invalid}
            let matches=live.filter{$0.kube?.context==k.context}
            if let row=matches.first{
                guard updates,matches.count==1,let old=row.kube,!k.sameSource(old) else{continue}
                var item=row
                k.preferred=old.preferred
                // A replaced identity always demands a new binding.
                item.kubePayload=k.payload;item.user=k.identity;item.tool=nil
                result.append(Mutation(op:"edit",row:item))
            }else{
                k.preferred=k.preferred && !preferred
                if k.preferred{preferred=true}
                let tool=k.eks==nil && !k.unavailable ? binding:nil
                let item=Row(group:group,title:k.context,user:k.identity,kind:"Kubernetes",tool:tool,kubePayload:k.payload)
                result.append(Mutation(op:"edit",row:item,newID:UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()))
            }
        }
        return result
    }
}

import Foundation

extension TouchRequest {
    static func command(_ command:ExecCommand?,op:String,rule:ToolRule,caller:Caller?,shortcut:String,row:Row,
                        file:URL,remember:Bool,error:String,kube:KubePlan?=nil)->Self{
        let agent=op=="agent"
        let raw:[String]
        if let command {
            raw=shortcut=="yes" || shortcut=="cove" ?
                (shortcut=="cove" ? ["cove",rule.alias]:[rule.alias])+Array(command.argv.dropFirst()):
                ["cove","exec",rule.alias,"--"]+command.argv
        }else{raw=["cove",op,rule.alias]}
        let source=caller?.chain.map{Caller.safe($0.summary)}.joined(separator:" ← ") ?? "Cove 应用内操作"
        let user=Caller.safe(NSUserName())+(caller.map{" · UID \($0.uid) · Cove PID \($0.peer.pid)"} ?? "")
        var fields=[Field("person.crop.circle","本机用户",user),
                    Field("arrow.turn.down.right","调用来源",source.isEmpty ? "父进程不可见":source)]
        var extra=[Field("lock","密码库",Caller.safe(file.lastPathComponent))]
        if let caller,!caller.chain.isEmpty {
            extra.append(Field("point.3.connected.trianglepath.dotted","进程路径",caller.chain.map{Caller.safe($0.path)}.joined(separator:"\n")))
        }
        if let plan=kube{
            let k=plan.profile,op=plan.call
            let ns=op.allNamespaces ? "所有命名空间":op.verb=="apply" && op.namespace==nil ? k.namespace+"（清单可能另有指定）":op.namespace ?? k.namespace
            fields.insert(contentsOf:[Field("network","集群",k.cluster+" · "+k.server),
                Field("square.stack.3d.up","上下文",k.context+" · "+ns),
                Field("person.badge.key","身份",k.identity+" · "+k.method)],at:0)
            if let aws=plan.aws,let eks=k.eks{
                fields.insert(Field("cloud","AWS",aws.label+" · "+eks.region+" / "+eks.name),at:3)
                extra.append(Field("terminal","AWS CLI",Caller.safe(aws.tool?.program ?? "")))
            }
            fields.append(Field("folder","执行目录",Caller.safe(rule.project)))
            extra.append(Field("terminal","实际程序",Caller.safe(rule.program)))
            if let hash=plan.manifestHash{extra.append(Field("doc","清单 SHA-256",hash.map{String(format:"%02x",$0)}.joined()))}
            return Self(title:"Kubernetes 授权",symbol:"hexagon",subject:k.context,badge:op.verb,
                command:raw.map(Caller.quote).joined(separator:" "),fields:fields,extra:extra,
                notice:op.warning+(remember ? "":" 仅限这一次。"),warning:error,
                canRemember:remember && op.access == .remember && error.isEmpty)
        }
        if agent {
            fields.append(Field("key","密钥指纹",KeyInfo(row.secret)?.fingerprint ?? "未知"))
            fields.append(Field("terminal","实际程序","/usr/bin/ssh-add -t 300 -"))
        }else{
            fields.append(Field("folder","执行目录",Caller.safe(rule.project)))
            fields.append(Field("terminal","实际程序",Caller.safe(rule.program)))
            let names=row.api.items(row).map{Caller.safe($0.review)}.joined(separator:"\n")
            let env=Field("curlybraces","传入变量",names)
            if op=="run"{fields.append(env)}else{extra.append(env)}
        }
        return Self(title:agent ? "加载到系统 ssh-agent":"执行命令",symbol:agent ? "key.fill":"terminal.fill",
                    subject:(agent ? Caller.safe(row.label):Caller.safe(row.api.serviceName))+"  ·  "+rule.alias,
                    badge:agent ? "5 分钟":Caller.safe(row.api.environment),
                    command:raw.map(Caller.quote).joined(separator:" "),fields:fields,extra:extra,
                    notice:agent ? "锁库不会提前移除密钥。5 分钟内，能访问代理的程序都能请求签名。":"程序及其子进程可以读取和发送凭据。",
                    warning:error,canRemember:["exec","run"].contains(op) && remember && error.isEmpty)
    }
}

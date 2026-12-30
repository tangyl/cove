import AppKit

// Search a deliberately smaller field set than the GUI. Exclude raw URLs,
// usernames, notes, attachments, environment values and OTPs even as predicates.
enum Diagnostics{
    static func search(_ query:String,in rows:[Row])->String{
        let tokens=query.split(whereSeparator:{$0.isWhitespace}).map(String.init)
        guard !tokens.isEmpty else{return "请提供搜索词"}
        var lines=[String](),count=0
        for row in rows where !row.bin && row.isolated != true{
            let kind=["登录","API Key","SSH 密钥","Kubernetes","服务器","安全笔记","文件"].contains(row.kind) ? row.kind:"条目"
            let alias=row.tool?.alias ?? ""
            let fields=[row.label,kind,row.host,row.server?.address ?? "",alias]+row.tags
            guard tokens.allSatisfy({term in fields.contains{$0.localizedCaseInsensitiveContains(term)}}) else{continue}
            count+=1
            if count<=50{
                lines.append([kind,Caller.safe(String(row.label.prefix(128))),String(row.id.prefix(8))].joined(separator:"  "))
            }
        }
        lines.append("共 \(count) 项"+(count>50 ? " · 仅显示前 50 项，请缩小搜索范围":""))
        return lines.joined(separator:"\n")
    }
    static func bindings(_ rules:[ToolRule])->String{
        var failures=0,aliases=Set<String>(),conflicts=0
        for rule in rules{
            if !ToolRule.directAlias(rule.alias) || !aliases.insert(rule.alias).inserted{conflicts+=1}
            if (try? rule.resolved(rule.project))==nil || (!rule.project.isEmpty && (try? URL(fileURLWithPath:rule.project).resourceValues(forKeys:[.isDirectoryKey]).isDirectory) != true){failures+=1}
        }
        return "程序绑定  \(rules.count) 项 · \(failures) 项待复核 · \(conflicts) 个别名冲突"
    }
}

extension Library{
    func doctor()async->String{
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "测试版"
        var lines=["Cove "+version+" · CLI 已连接","密码库    "+(opened ? "已解锁":"已锁定")]
        lines+=["全局快捷键  "+(hotkeyOK ? "已注册":"未注册，可在应用内使用 ⌘K"),
                "本机读写组件  "+(FileManager.default.isExecutableFile(atPath:"/opt/homebrew/bin/node") && workerURL != nil ? "已找到":"未找到")]
        lines.append("菜单栏    "+(hasStatusMenu ? "已就绪":"不可用")+(reviewPanel == nil ? "":" · 1 项待审批"))
        guard opened else{return (lines+["解锁后可检查同步、本机授权、程序绑定与 SSH Agent。"]).joined(separator:"\n")}
        let token=session,cache=listCache
        let rules=rows.compactMap{!$0.bin && $0.kind=="API Key" ? $0.tool:nil}
        let info=await Task.detached(priority:.utility){()->String in
            let agent=(try? AgentInventory.fingerprints())==nil ? "未连接或不可用":"已连接"
            return Diagnostics.bindings(rules)+"\nSSH Agent  "+agent
        }.value
        guard token==session,opened,cache===listCache else{return "密码库已变化，请重新运行检查。"}
        let areas=AccessArea.allCases.filter{$0 != .control && paused($0)}.map{$0.rawValue}
        let kube=rows.filter{!$0.bin && $0.isKube}
        if !kube.isEmpty{lines.append("Kubernetes  \(kube.count) 个上下文 · \(kube.filter{$0.tool != nil}.count) 个已绑定")}
        if !unlockReport.isEmpty{lines.append("解锁      "+unlockReport)}
        if replica != nil{lines.append("本机副本  "+(replicaPending ? "有待同步更改":replicaVerified ? "已核对":"尚未核对"))}
        lines+=["保存      \(pendingWrites) 项待写入 · \(pendingItems.count) 份恢复记录",
                "同步      "+cloud+(stale ? " · 需核对":""),
                "本机日志  "+(local != nil && localWarning.isEmpty ? "可用":"需检查"),
                "授权记录  "+(!approvalError.isEmpty ? "异常":approvalsLoaded ? "已加载":"按需读取，尚未检查"),
                "暂停授权  "+(areas.isEmpty ? "无":areas.joined(separator:"、")),
                "凭据提醒  \(summary.due) 项",info]
        return lines.joined(separator:"\n")
    }
    func developerRequest(_ q:Msg,_ h:FileHandle)async{
        guard let caller=Caller(h) else{try? PipeIO.send(["error":"无法确认调用者。"],h);return}
        let token=session
        let output:String
        if q["action"]=="doctor"{
            output=await doctor()
        }else{
            guard replicaReady,opened,canMerge,!stale,!managingApprovals,!managingBackups,!showWorkspace,!duplicatesOpen,
                  !paused(.command),let query=q["query"],!query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  query.utf8.count<=512 else{try? PipeIO.send(["error":"请解锁并完成当前操作，确认命令行访问未暂停。"],h);return}
            let cache=listCache,snapshot=rows
            output=await Task.detached{Diagnostics.search(query,in:snapshot)}.value
            guard opened,canMerge,cache===listCache,!stale,!paused(.command) else{try? PipeIO.send(["error":"库状态已变化，请重试。"],h);return}
        }
        guard session==token,Caller(h)==caller else{try? PipeIO.send(["error":"调用状态已变化。"],h);return}
        try? await VaultCLI.reply(output,h)
    }
}

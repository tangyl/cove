import SwiftUI

private enum CenterAction {
    case clear,temporary,all,reset,discard,removeAgent(String,String)
    var title:String{
        switch self{
        case .clear:return "清空本机操作记录"
        case .temporary:return "撤销所有临时命令授权"
        case .all:return "撤销所有命令授权"
        case .discard:return "清除隔离的长期授权"
        case .reset:return "重置本机授权和记录"
        case .removeAgent:return "从系统代理移除此密钥"
        }
    }
    var detail:String{
        switch self{
        case .clear:return "清空后无法恢复，已记住的授权仍然有效。"
        case .temporary:return "撤销 15 分钟、1 小时和本次解锁授权。长期授权和已启动的进程不受影响。"
        case .all:return "所有已记住的命令下次使用时都需要重新批准。已启动的进程不受影响。"
        case .discard:return "清除本库在当前 Mac 上的所有长期命令授权，保留本机审计和密钥。以后每条命令首次调用都需重新审批。"
        case .reset:return "此操作会删除本库在当前 Mac 上的授权、记录和本地授权密钥。主库保持不变。"
        case .removeAgent(_,let fingerprint):return fingerprint+"\n系统代理由多个程序共用。即使其他程序也加载过这把密钥，移除后也无法再通过此代理使用。"
        }
    }
}

private struct ProgramStatus:View{
    @ObservedObject var m:Library
    let row:Row,rule:ToolRule
    @State private var proposed:ToolRule?
    @State private var confirming=false
    @State private var verifying=false
    @State private var status:String?
    @State private var valid=false
    var body:some View{
        VStack(alignment:.leading,spacing:7){
            Text(verbatim:rule.program).font(.caption.monospaced()).textSelection(.enabled)
            Text("目录  "+(rule.project.isEmpty ? "调用时确认":rule.project)).foregroundStyle(.secondary)
            HStack{
                if verifying{ProgressView().controlSize(.small)}
                if let status{Text(status).foregroundStyle(valid ? Color.green:Color.orange)}
                else{Text("绑定时 · "+(rule.signatureLabel ?? "尚未核验")).foregroundStyle(.secondary)}
                Spacer()
                Button("复核程序"){
                    verifying=true
                    Task{
                        let current=rule
                        proposed=nil
                        let candidate=await Task.detached(priority:.utility){try? current.replacement()}.value
                        verifying=false
                        guard m.opened,m.activeRow(row.id)==row else{return}
                        guard let candidate else{status="找不到原程序或签名无效，请手动核对。";valid=false;return}
                        valid=candidate.program==rule.program && candidate.digest==rule.digest
                        status=valid ? "指纹一致 · "+(candidate.signatureLabel ?? ""):"程序路径或指纹有变化，原绑定已阻止调用。"
                        if !valid{proposed=candidate}
                    }
                }.disabled(verifying || !m.canMerge)
            }
            if let proposed{
                VStack(alignment:.leading,spacing:7){
                    Text("原绑定  "+(rule.signatureLabel ?? "未记录签名")).foregroundStyle(.secondary)
                    Text("更新后  "+(proposed.signatureLabel ?? "未知签名")).fontWeight(.semibold)
                    Text(verbatim:proposed.program).textSelection(.enabled)
                    Text("新 SHA-256  "+proposed.digest).textSelection(.enabled)
                    Button("核对并重新绑定…"){confirming=true}
                        .disabled(!m.canMerge || m.stale || !m.approvalError.isEmpty || !m.approvalsLoaded)
                        .confirmationDialog("信任更新后的程序？",isPresented:$confirming,titleVisibility:.visible){
                            Button("验证 Touch ID 并更新"){
                                Task{await m.rebind(row,to:proposed)}
                            }
                        }message:{Text("请先核对程序来源和签名。更新会写入主库，并使原绑定的已记住授权失效。")}
                }.font(.caption.monospaced()).padding(10).background(Color.orange.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
            }
            if !rule.digest.isEmpty {Text("SHA-256  "+rule.digest).font(.caption2.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)}
        }.font(.callout)
    }
}

struct ApprovalPanel:View{
    @ObservedObject var m:Library
    @State private var section=AccessArea.command
    @State private var bindings=false
    @State private var wildOnly=true
    @State private var query=""
    @State private var eventArea:AccessArea?
    @State private var outcome:AuditResult?
    @State private var confirmation:CenterAction?
    @State private var loaded:Set<String>?
    @State private var checking=false
    @State private var agentStatus=""
    @State private var selectedGrant:UUID?
    @State private var removing=false
    private var grants:[ApprovalEntry]{m.approvals.active}
    private var title:String{section == .control ? "操作审计":section == .files ? "文件导出":section == .browser ? "浏览器与泛域名":section.rawValue}
    private var info:String{
        switch section{
        case .command:return "暂停会阻止 exec、run 和对应别名的新调用。已启动的程序继续运行。"
        case .browser:return "精确网址唯一匹配时验证后直填。泛域名始终确认。暂停后 Edge 无法请求账号、填充或保存。"
        case .agent:return "每次加载限时 5 分钟。锁库和暂停加载都不会移除已在系统代理中的密钥。"
        case .files:return "每次导出请核对目标后触碰 Touch ID。暂停会阻止从界面、Finder 拖出和命令行导出，仍可导入。"
        case .control:return "本机当前库最近 \(ApprovalBook.historyLimit) 条。命令已脱敏。批准交付后，外部执行结果需另行核对。"
        }
    }
    private var filtered:[Row]{
        m.rows.filter{row in
            guard !row.bin else{return false}
            switch section{
            case .command:guard row.kind=="API Key",row.tool != nil else{return false}
            case .browser:
                guard row.kind=="登录",!wildOnly || row.loginDomains != nil,
                      row.loginDomains != nil || ([row.url]+row.links).contains(where:{httpsOrigin($0) != nil}) else{return false}
            case .agent:guard row.kind=="SSH 密钥" else{return false}
            case .files:guard row.isFile else{return false}
            default:return false
            }
            if query.isEmpty{return true}
            let origins=([row.url]+row.links).compactMap(httpsOrigin)
            let patterns=(row.loginDomains?.include ?? [])+(row.loginDomains?.exclude ?? [])
            return matches([row.label,row.tool?.alias ?? "",row.tool?.program ?? ""]+origins+patterns)
        }
    }
    private func matches(_ fields:[String])->Bool{query.isEmpty || fields.contains{$0.localizedCaseInsensitiveContains(query)}}
    private func locate(_ row:Row){
        m.filter("all");m.chosen=row.id
        if !row.isFile{m.centerEditID=row.id}
        m.managingApprovals=false
    }
    private func refreshAgent()async{
        guard !checking else{return}
        checking=true
        let list=await Task.detached(priority:.utility){try? AgentInventory.fingerprints()}.value
        loaded=list;checking=false
        if let list{m.agentUntil=m.agentUntil.filter{list.contains($0.key)}}
        agentStatus=list==nil ? "无法读取当前 Mac 的系统代理。":"已按公钥指纹核对 · "+Date().formatted(date:.omitted,time:.standard)
    }
    private func apply(_ action:CenterAction){
        switch action{
        case .all:m.revoke()
        case .temporary:m.revoke(temporaryOnly:true)
        case .discard:m.discardInterruptedGrants()
        case .reset:m.resetApprovals()
        case .clear:
            var next=m.approvals;next.events=[];m.storeApprovals(next)
        case .removeAgent(let id,let fingerprint):
            guard m.opened,m.managingApprovals,!removing,let row=m.rows.first(where:{$0.id==id && !$0.bin && $0.kind=="SSH 密钥"}),
                  let key=KeyInfo(row.secret),key.fingerprint==fingerprint else{return}
            let token=m.session
            removing=true
            Task{
                let ok=await Task.detached{(try? AgentInventory.remove(key)) != nil}.value
                m.audit(.agent,ok ? .revoked:.failed,"从代理移除",rowID:id,label:row.tool?.alias ?? "",token:token)
                await refreshAgent()
                removing=false
                if !ok{agentStatus="未能确认移除，请检查当前代理状态。"}
            }
        }
    }
    var body:some View{
        HStack(spacing:0){
            sidebar
            Divider()
            VStack(alignment:.leading,spacing:12){
                HStack{
                    Text(title).font(.title2.bold())
                    Spacer()
                    if section != .control {
                        let off=m.paused(section)
                        Button(off ? "恢复"+(section == .agent ? "加载":"使用"):"暂停"+(section == .agent ? "加载":"使用")){
                            m.setPaused(section,!off)
                        }.disabled(m.loadingApprovals || removing)
                    }
                    Button("完成"){m.managingApprovals=false}.keyboardShortcut(.cancelAction).disabled(removing)
                }
                Text(info).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if m.loadingApprovals{ProgressView("正在打开本机授权库…").controlSize(.small)}
                if !m.approvalError.isEmpty{
                    HStack{
                        Text(m.approvalError).foregroundStyle(.orange)
                        Spacer()
                        if m.pendingRevocation != nil{
                            Button("重试撤销"){m.retryRevocation()}
                        }else if m.approvalDisk?.needsRecovery==true{
                            Button("清除隔离授权…"){confirmation = .discard}
                        }
                        Button("重置…"){confirmation = .reset}
                    }
                }
                controls
                Divider()
                if section == .control{history}
                else if section == .command && !bindings{permissions}
                else{resources}
            }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.frame(width:840,height:560).interactiveDismissDisabled(removing)
        .task{await m.loadApprovals()}
        .task(id:section){
            guard section == .agent else{return}
            while !Task.isCancelled && m.opened{
                await refreshAgent()
                do{try await Task.sleep(for:.seconds(10))}catch{return}
            }
        }
        .confirmationDialog(confirmation?.title ?? "",isPresented:Binding(get:{confirmation != nil},set:{if !$0{confirmation=nil}}),titleVisibility:.visible,presenting:confirmation){action in
            Button(action.title,role:.destructive){apply(action)}
            Button("取消",role:.cancel){}
        }message:{action in Text(action.detail)}
    }
    private var sidebar:some View{
        VStack(alignment:.leading,spacing:6){
            Label("授权中心",systemImage:"checkmark.shield.fill").font(.title3.bold()).padding(.horizontal,9).padding(.bottom,18)
            ForEach(AccessArea.allCases){item in
                if item == .control{Divider().padding(.vertical,7)}
                Button{
                    section=item;query="";selectedGrant=nil
                }label:{
                    HStack(spacing:8){
                        Image(systemName:item == .control ? "clock.arrow.circlepath":item.icon).frame(width:19)
                        Text(item == .control ? "操作审计":item == .files ? "文件导出":item.rawValue)
                        Spacer()
                        if m.paused(item){Image(systemName:"pause.circle.fill").foregroundStyle(.orange)}
                        else if item == .command{Text("\(grants.count)").font(.caption.monospacedDigit())}
                    }.padding(.horizontal,9).frame(height:34).contentShape(Rectangle())
                }.buttonStyle(.plain).background(section==item ? blue.opacity(0.13):.clear,in:RoundedRectangle(cornerRadius:8)).foregroundStyle(section==item ? blue:Color.primary)
            }
            Spacer()
            Text("仅在这台 Mac 上").font(.caption).foregroundStyle(.secondary)
            Text(m.file?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle).font(.callout)
        }.padding(14).padding(.vertical,9).frame(width:174).background(blue.opacity(0.04))
    }
    @ViewBuilder private var controls:some View{
        HStack{
            if section == .command{
                Picker("",selection:$bindings){
                    Text("已记住的命令").tag(false)
                    Text("程序绑定").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:220)
            }else if section == .browser{
                Picker("",selection:$wildOnly){
                    Text("泛域名").tag(true);Text("全部网站").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width:195)
            }else if section == .control{
                Picker("",selection:$eventArea){
                    Text("全部类型").tag(AccessArea?.none)
                    ForEach(AccessArea.allCases){area in Text(area.rawValue).tag(Optional(area))}
                }.labelsHidden().frame(width:114)
                Picker("",selection:$outcome){
                    Text("全部结果").tag(AuditResult?.none)
                    ForEach(AuditResult.allCases,id:\.self){value in Text(value.rawValue).tag(Optional(value))}
                }.labelsHidden().frame(width:112)
            }
            TextField("搜索",text:$query).textFieldStyle(.roundedBorder)
            if section != .control{
                Button("查看记录"){
                    eventArea=section;outcome=nil;query="";section = .control
                }.buttonStyle(.link)
            }
        }
        if section == .agent{
            HStack{
                if checking{ProgressView().controlSize(.small)}
                Text(agentStatus).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("重新核对"){Task{await refreshAgent()}}.disabled(checking || removing)
            }
        }
    }
    private func empty(_ text:String)->some View{
        VStack(spacing:10){
            Image(systemName:section.icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var permissions:some View{
        let items=grants.filter{matches([$0.alias,$0.command,$0.directory,$0.source,$0.program,$0.id.uuidString])}
        return VStack(spacing:12){
            if items.isEmpty{
                VStack(spacing:12){
                    Image(systemName:"terminal").font(.largeTitle).foregroundStyle(.secondary)
                    Text(query.isEmpty ? "暂无已记住的命令":"没有匹配的命令")
                    if query.isEmpty{
                        Text("下次审批时可选择 15 分钟、1 小时或至锁库。").foregroundStyle(.secondary)
                        Button("查看程序绑定"){bindings=true}.buttonStyle(.link)
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            else{ScrollView{
                LazyVStack(alignment:.leading,spacing:10){
                    ForEach(items){entry in
                        VStack(alignment:.leading,spacing:7){
                            HStack{
                                Text(entry.alias).bold()
                                Text(entry.scope.rawValue).foregroundStyle(blue)
                                if let until=entry.expires{Text("到期 "+until.formatted(date:.omitted,time:.standard)).font(.caption)}
                                Spacer()
                                Text(entry.when,format:.dateTime.month().day().hour().minute()).foregroundStyle(.secondary).font(.caption)
                                Button("撤销",role:.destructive){m.revoke(id:entry.id)}.disabled(!m.approvalError.isEmpty)
                            }
                            Text(entry.command).font(.body.monospaced()).textSelection(.enabled)
                            Text("目录  "+entry.directory).textSelection(.enabled).foregroundStyle(.secondary)
                            DisclosureGroup("来源与程序",isExpanded:Binding(get:{selectedGrant==entry.id},set:{selectedGrant=$0 ? entry.id:nil})){
                                VStack(alignment:.leading,spacing:5){
                                    Text("调用来源  "+entry.source)
                                    Text("授权程序  "+entry.program)
                                    Text("授权 ID  "+entry.id.uuidString)
                                }.font(.caption).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                            }
                        }.padding(13).background(subtle,in:RoundedRectangle(cornerRadius:10))
                    }
                }
            }}
            HStack{
                Text("命令已脱敏，可用授权 ID 区分相似记录。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("撤销临时授权…"){confirmation = .temporary}.disabled(!grants.contains{$0.scope.temporary})
                Button("全部撤销…"){confirmation = .all}.disabled(grants.isEmpty)
            }.disabled(!m.approvalError.isEmpty)
        }
    }
    private var resources:some View{
        let items=filtered
        return Group{
            if items.isEmpty{empty("没有符合条件的条目")}
            else{ScrollView{
                LazyVStack(alignment:.leading,spacing:10){
                    ForEach(items){row in resource(row)}
                }
            }}
        }
    }
    private func resource(_ row:Row)->some View{
        VStack(alignment:.leading,spacing:7){
            HStack{
                Badge(row:row,size:26)
                Text(row.label).fontWeight(.semibold).lineLimit(1)
                if let alias=row.tool?.alias{Text(alias).font(.callout.monospaced()).foregroundStyle(blue)}
                if row.expired{Text("已过期").foregroundStyle(.orange)}
                Spacer()
                Button(row.isFile ? "查看":"编辑…"){locate(row)}.disabled(m.stale || removing)
            }
            switch section{
            case .command:
                if let rule=row.tool{ProgramStatus(m:m,row:row,rule:rule).id(rule.digest+rule.program)}
            case .browser:
                if let rules=row.loginDomains{
                    Text("匹配  "+rules.include.joined(separator:"  ")).foregroundStyle(blue)
                    if !rules.exclude.isEmpty{Text("排除  "+rules.exclude.joined(separator:"  ")).foregroundStyle(.secondary)}
                }
                let sites=([row.url]+row.links).compactMap(httpsOrigin)
                if !sites.isEmpty{Text("精确  "+sites.joined(separator:"  ")).foregroundStyle(.secondary)}
            case .files:
                Text(row.isolated==true ? "已隔离":row.guarded==true ? "查看和导出均需验证":"导出时验证 Touch ID").foregroundStyle(.secondary)
            case .agent:
                if let key=KeyInfo(row.secret){
                    Text(key.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    HStack{
                        Text(row.tool==nil ? "未绑定":"允许逐次申请加载").foregroundStyle(.secondary)
                        Spacer()
                        if let loaded{
                            if loaded.contains(key.fingerprint){
                                TimelineView(.periodic(from:.now,by:1)){_ in
                                    Text(m.agentLabel(key.fingerprint)).monospacedDigit().foregroundStyle(.green)
                                }
                                Button("移除…"){confirmation = .removeAgent(row.id,key.fingerprint)}.disabled(removing || checking)
                            }else{Text("未加载").foregroundStyle(.secondary)}
                        }
                    }
                }else{Text("未识别出 OpenSSH 公钥指纹").foregroundStyle(.secondary)}
            case .control:EmptyView()
            }
        }.padding(12).background(subtle,in:RoundedRectangle(cornerRadius:10))
    }
    private var history:some View{
        let items=m.approvals.events.filter{event in
            (eventArea==nil || eventArea==event.channel) && (outcome==nil || outcome==event.outcome) &&
            (query.isEmpty || matches([event.alias,event.action,event.command?.text ?? "",event.source,event.directory,event.program ?? "",event.grantID?.uuidString ?? "",event.rowID.flatMap{m.activeRow($0)?.label} ?? ""]))
        }
        return VStack{
            if items.isEmpty{empty("暂无匹配记录")}
            else{ScrollView{
                LazyVStack(alignment:.leading,spacing:0){
                    ForEach(items){event in
                        eventRow(event,title:event.rowID.flatMap{m.activeRow($0)?.label})
                        Divider()
                    }
                }
            }}
            HStack{
                Text("\(items.count) 条记录").foregroundStyle(.secondary)
                Spacer()
                Button("清空全部记录…"){confirmation = .clear}.disabled(m.approvals.events.isEmpty || !m.approvalError.isEmpty)
            }
        }
    }
    private func eventRow(_ e:ApprovalEvent,title:String?)->some View{
        HStack(alignment:.top,spacing:12){
            Image(systemName:e.channel.icon).foregroundStyle(blue).frame(width:30,height:30).background(blue.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
            VStack(alignment:.leading,spacing:5){
                HStack{
                    Text(title==nil && e.alias.isEmpty ? e.channel.rawValue:[title,e.alias.isEmpty ? nil:e.alias].compactMap{$0}.joined(separator:" · ")).fontWeight(.medium).lineLimit(2)
                    Spacer()
                    Text(e.date,format:.dateTime.year().month().day().hour().minute().second()).foregroundStyle(.secondary).font(.caption.monospacedDigit())
                }
                HStack{
                    Text(e.outcome.rawValue).foregroundStyle([AuditResult.denied,.failed,.blocked].contains(e.outcome) ? Color.orange:blue)
                    Text(e.action).lineLimit(2)
                }
                if let command=e.command{
                    Text(command.text).font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityLabel("脱敏命令 "+command.text)
                }
                Text(e.source).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if !e.directory.isEmpty || e.program != nil || e.grantID != nil{
                    DisclosureGroup("调用详情"){
                        VStack(alignment:.leading,spacing:4){
                            if !e.directory.isEmpty{Text("目录  "+e.directory)}
                            if let program=e.program{Text("程序  "+program)}
                            if let digest=e.digest{Text("SHA-256  "+digest).font(.caption2.monospaced())}
                            if let id=e.grantID{Text("授权 ID  "+id.uuidString)}
                        }.font(.caption).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    }.font(.caption)
                }
            }
        }.padding(.vertical,11)
    }
}

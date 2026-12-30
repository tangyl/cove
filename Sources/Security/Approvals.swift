import Foundation
import CryptoKit

enum ApprovalScope:String,Codable,CaseIterable {
    case once="仅这一次",quarter="15 分钟",hour="1 小时",session="本次解锁",permanent="始终允许"
    var duration:TimeInterval?{self == .quarter ? 900:self == .hour ? 3600:nil}
    var temporary:Bool{self != .once && self != .permanent}
}

struct ApprovalEntry:Codable,Identifiable {
    let id:UUID
    private(set) var when:Date
    private var started:TimeInterval?
    let target:Data
    let parserRevision:Int?
    let rowID:String
    let credential:Data
    let alias,directory,source,program:String
    private(set) var command:String
    private var redacted:Bool?
    // The old display string cannot be reliably parsed back into argv.
    // Keep the exact matching identity and authorization scope unchanged.
    mutating func sanitizeLegacyCommand()->Bool {
        guard redacted != true else{return false}
        command=alias+" · 旧版授权，参数已隐藏"
        redacted=true
        return true
    }
    var scope:ApprovalScope
    var expires:Date?{scope.duration.map{when.addingTimeInterval($0)}}
    func active(at now:Date=Date(),uptime:TimeInterval=ProcessInfo.processInfo.systemUptime)->Bool{
        guard let duration=scope.duration else{return scope != .once}
        guard let started else{return false}
        let elapsed=now.timeIntervalSince(when)
        return elapsed>=0 && elapsed<duration && uptime>=started && uptime-started<duration
    }
    static func identity(_ row:Row)throws->Data {
        let encoder=JSONEncoder();encoder.outputFormatting = [.sortedKeys]
        var value=row
        value.star=false;value.notes="";value.changed="";value.history=0;value.group="";value.tags=[]
        return Data(SHA256.hash(data:try encoder.encode(value)))
    }
    init(row:Row,rule:ToolRule,op:String,args:[String],paths:[String],scope:ApprovalScope)throws{
        id=UUID();when=Date();started=scope.duration==nil ? nil:ProcessInfo.processInfo.systemUptime;rowID=row.id;credential=try Self.identity(row)
        alias=rule.alias;directory=rule.project;program=rule.program;self.scope=scope
        source=paths.map(Caller.safe).joined(separator:" ← ")
        command=CommandSummary(op:op,rule:rule,args:args).text
        redacted=true
        var info=stat()
        guard !row.id.isEmpty,!row.bin,(row.kind=="API Key" || row.isKube),!rule.digest.isEmpty,
              !paths.isEmpty,stat(directory,&info)==0,info.st_mode & S_IFMT == S_IFDIR else{throw Failure.invalid}
        var fields=[[op,alias,program,rule.digest,directory,String(info.st_dev),String(info.st_ino)],args,paths]
        parserRevision=CommandParsers.lookup(program)?.revision
        if let parserRevision{fields.append(["parser",String(parserRevision)])}
        target=Data(SHA256.hash(data:credential + (try JSONEncoder().encode(fields))))
    }
    func granting(_ scope:ApprovalScope)->Self{
        var copy=self;copy.scope=scope;copy.when=Date()
        copy.started=scope.duration==nil ? nil:ProcessInfo.processInfo.systemUptime
        return copy
    }
}
enum AccessArea:String,Codable,CaseIterable,Identifiable {
    case command="命令行",browser="浏览器",agent="SSH Agent",files="文件",control="管理"
    var id:String{rawValue}
    var icon:String{
        switch self{case .command:return "terminal";case .browser:return "globe";case .agent:return "key";case .files:return "folder";case .control:return "slider.horizontal.3"}
    }
}
enum AuditResult:String,Codable,CaseIterable {
    case allowed="已批准",done="已完成",denied="已拒绝",blocked="已阻止",failed="失败",revoked="已撤销"
}
struct ApprovalEvent:Codable,Identifiable {
    let id:UUID
    let date:Date
    let alias,action,source,directory:String
    var area:AccessArea?
    var result:AuditResult?
    var rowID:String?
    var grantID:UUID?
    var program:String?
    var digest:String?
    var command:CommandSummary?
    var channel:AccessArea{area ?? .command}
    var outcome:AuditResult{
        result ?? (action.contains("撤销") ? .revoked:action.contains("拒绝") || action.contains("未通过") ? .denied:.allowed)
    }
}
struct ApprovalBook:Codable {
    private enum CodingKeys:String,CodingKey { case grants,events }
    private(set) var needsRewrite=false
    private mutating func sanitize(){
        for index in grants.indices {
            if grants[index].sanitizeLegacyCommand(){needsRewrite=true}
        }
    }
    var grants=[ApprovalEntry]()
    var events=[ApprovalEvent]()
    mutating func remember(_ entry:ApprovalEntry){
        guard entry.scope != .once else{return}
        grants.removeAll{$0.target==entry.target}
        grants.insert(entry,at:0)
    }
    func match(_ entry:ApprovalEntry?)->ApprovalScope?{
        guard let entry else{return nil}
        return grants.first{$0.target==entry.target && $0.active()}?.scope
    }
    var active:[ApprovalEntry]{grants.filter{$0.active()}}
    mutating func revoke(id:UUID?=nil,temporaryOnly:Bool=false,source:String="Cove")->Int{
        let removed=active.filter{(id==nil || $0.id==id) && (!temporaryOnly || $0.scope.temporary)}
        let keys=Set(removed.map(\.id))
        grants.removeAll{keys.contains($0.id) || !$0.active()}
        for grant in removed{
            record(grant.alias,"撤销 · "+grant.scope.rawValue,source,"",area:.control,result:.revoked,rowID:grant.rowID,grantID:grant.id)
        }
        return removed.count
    }
    mutating func prune(_ rows:[Row]){
        let old=grants
        grants=old.filter{grant in
            grant.active() && grant.parserRevision==CommandParsers.lookup(grant.program)?.revision && rows.contains{!$0.bin && $0.id==grant.rowID && $0.tool != nil && (try? ApprovalEntry.identity($0))==grant.credential}
        }
        let retained=Set(grants.map(\.id))
        for grant in old where grant.active() && !retained.contains(grant.id){
            record(grant.alias,"凭据、程序或命令规则已变化","Cove","",area:.control,result:.revoked,rowID:grant.rowID,grantID:grant.id)
        }
    }
    static let historyLimit=500
    mutating func record(_ alias:String,_ action:String,_ source:String,_ directory:String,area:AccessArea = .command,result:AuditResult?=nil,rowID:String?=nil,grantID:UUID?=nil,program:String?=nil,digest:String?=nil,command:CommandSummary?=nil){
        events.insert(ApprovalEvent(id:UUID(),date:Date(),alias:alias,action:action,source:source,directory:directory,area:area,result:result,rowID:rowID,grantID:grantID,program:program,digest:digest,command:area == .command ? command:nil),at:0)
        events=Array(events.prefix(Self.historyLimit))
    }
    func sealed(_ key:SymmetricKey,binding:Data)throws->Data {
        var local=self;local.grants.removeAll{$0.scope != .permanent};local.sanitize()
        guard let box=try AES.GCM.seal(JSONEncoder().encode(local),using:key,authenticating:binding).combined else{throw Failure.verify}
        return box
    }
    static func read(_ data:Data,key:SymmetricKey,binding:Data)throws->Self{
        let raw=try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key,authenticating:binding)
        var stored=try JSONDecoder().decode(Self.self,from:raw)
        // Session and timed approvals never survive a lock, including legacy data.
        stored.grants.removeAll{$0.scope != .permanent}
        stored.sanitize()
        return stored
    }
}

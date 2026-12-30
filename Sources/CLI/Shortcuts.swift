import AppKit
import CryptoKit

// No shell scripts or credential values on disk. A link always points to this signed executable.
struct ShortcutManager {
    let folder:URL
    let executable:String
    let search:[URL]
    static let reserved=Set("cove cove2 cd alias unalias command source exec export eval exit return read printf test pwd type unset time wait set env shift trap true false echo history local functions hash jobs fg bg kill umask ulimit pushd popd dirs builtin autoload bindkey logout disown rehash which where whence compgen complete declare typeset break continue enable disable getopts let select then else fi if case esac do done for in until while function repeat coproc noglob sudo".split(separator:" ").map(String.init))
    static var installed:Self?{
        guard let executable=Bundle.main.executableURL?.path else{return nil}
        let folder=URL(fileURLWithPath:"/opt/homebrew/bin")
        let home=FileManager.default.homeDirectoryForCurrentUser.path
        let path=(ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator:":").map(String.init)
        let more=["/usr/bin","/bin","/sbin","/usr/sbin","/usr/local/bin","/opt/homebrew/sbin",home+"/.local/bin",home+"/bin",home+"/.cargo/bin"]
        return Self(folder:folder,executable:executable,search:Set(path+more).filter{$0.hasPrefix("/") && $0 != folder.path}.map{URL(fileURLWithPath:$0)})
    }
    func owns(_ name:String)->Bool{
        guard ToolRule.validAlias(name),!Self.reserved.contains(name) else{return false}
        return (try? FileManager.default.destinationOfSymbolicLink(atPath:folder.appendingPathComponent(name).path))==executable
    }
    func sync(_ rows:[Row],previous:Set<String>,create:String?=nil,remove:String?=nil)->(Set<String>,[String:String]){
        let aliases=rows.compactMap{r -> String? in
            guard !r.bin,["API Key","SSH 密钥"].contains(r.kind),let a=r.tool?.alias,ToolRule.validAlias(a) else{return nil}
            return a
        }
        let counts=Dictionary(grouping:aliases,by:{$0})
        var managed=Set<String>(),errors=[String:String]()
        for name in previous where (counts[name]==nil || name==remove) && owns(name){
            if unlink(folder.appendingPathComponent(name).path) != 0 {managed.insert(name)}
        }
        for (name,items) in counts where name != remove && (name==create || previous.contains(name)){
            guard name==create || owns(name) else{continue}
            guard items.count==1 else{errors[name]="别名重复，请改名。";continue}
            if owns(name){managed.insert(name);continue}
            var info=stat()
            if Self.reserved.contains(name) || search.contains(where:{lstat($0.appendingPathComponent(name).path,&info)==0}){
                errors[name]="命令名已占用，未覆盖。仍可用 cove 加别名调用。";continue
            }
            let path=folder.appendingPathComponent(name).path
            if symlink(executable,path)==0 {managed.insert(name)}
            else {errors[name]=errno==EEXIST ? "同名文件已存在，未覆盖。仍可用 cove 加别名调用。":"无法创建快捷命令，请检查命令目录的写入权限。"}
        }
        return (managed,errors)
    }
}

extension Library {
    func syncShortcuts(_ saved:[Row],file:URL,create:String?=nil,remove:String?=nil){
        if opened && self.file==file {reconcileApprovals(saved)}
        #if !TESTING
        guard let manager=ShortcutManager.installed else{return}
        let k="shortcuts."+SHA256.hash(data:Data(file.standardizedFileURL.path.utf8)).map{String(format:"%02x",$0)}.joined()
        let previous=Set(UserDefaults.standard.stringArray(forKey:k) ?? [])
        let (current,errors)=manager.sync(saved,previous:previous,create:create,remove:remove)
        if current != previous{UserDefaults.standard.set(current.sorted(),forKey:k)}
        if opened && self.file==file {shortcutErrors=errors}
        #endif
    }
    func resolveShortcut(_ alias:String)->Msg{
        // Do not reveal whether an alias exists while the vault is locked.
        refreshLid()
        if canReviewLocked,ToolRule.validAlias(alias){return ["mode":"locked"]}
        guard replicaReady else{return ["error":syncRestriction]}
        guard opened,!busy,!savingChanges,!stale,!quitWaiting else{return ["error":"请先解锁 Cove 并等待保存完成。"]}
        let matches=rows.filter{!$0.bin && $0.tool?.alias==alias}
        guard ToolRule.validAlias(alias),matches.count==1,let row=matches.first,let rule=row.tool else{return ["error":"当前库中没有唯一的有效别名。"]}
        if row.kind=="SSH 密钥"{return ["mode":"agent"]}
        guard row.kind=="API Key" else{return ["error":"不支持此凭据。"]}
        if rule.allowExec==true{return ["mode":"exec","program":rule.automaticAliyun==true ? "aliyun":URL(fileURLWithPath:rule.program).lastPathComponent]}
        return ["mode":"run"]
    }
}

struct Caller:Equatable {
    struct ProcessInfo:Equatable{
        let pid,parent:pid_t
        let start,subsecond:UInt64
        let path:String
        init?(_ id:pid_t){
            var b=proc_bsdinfo(),buf=[CChar](repeating:0,count:4096)
            let size=Int32(MemoryLayout<proc_bsdinfo>.size)
            guard id>1,proc_pidinfo(id,PROC_PIDTBSDINFO,0,&b,size)==size,
                  proc_pidpath(id,&buf,UInt32(buf.count))>0 else{return nil}
            pid=id;parent=pid_t(b.pbi_ppid);start=b.pbi_start_tvsec;subsecond=b.pbi_start_tvusec
            path=String(cString:buf)
        }
        var summary:String {URL(fileURLWithPath:path).lastPathComponent+" ("+String(pid)+")"}
    }
    let peer:ProcessInfo
    let chain:[ProcessInfo]
    let uid:uid_t
    init?(_ connection:FileHandle){
        var p:pid_t=0,n=socklen_t(MemoryLayout<pid_t>.size),u:uid_t=0,g:gid_t=0
        guard getpeereid(connection.fileDescriptor,&u,&g)==0,u==getuid(),
              getsockopt(connection.fileDescriptor,SOL_LOCAL,LOCAL_PEERPID,&p,&n)==0,
              let first=ProcessInfo(p) else{return nil}
        peer=first;uid=u
        var parents=[ProcessInfo](),next=first.parent
        while parents.count<8,let item=ProcessInfo(next){parents.append(item);next=item.parent}
        chain=parents
    }
    var description:String{
        let user=NSUserName()+" (UID "+String(uid)+")"
        let source=chain.isEmpty ? "父进程不可见":chain.map{$0.summary}.joined(separator:" ← ")
        return Self.safe(user)+" · Cove PID "+String(peer.pid)+"\n来源  "+Self.safe(source)+(chain.first.map{"\n父进程  "+Self.safe($0.path)} ?? "")
    }
    static func safe(_ value:String)->String {
        value.unicodeScalars.map{scalar in
            if [.control,.format,.lineSeparator,.paragraphSeparator].contains(scalar.properties.generalCategory){return "\\u{"+String(scalar.value,radix:16)+"}"}
            return String(scalar)
        }.joined()
    }
    static func quote(_ word:String)->String{
        if word.range(of:"^[a-zA-Z0-9_./:@%+=,-]+$",options:.regularExpression)==word.startIndex..<word.endIndex{return word}
        return "'"+safe(word).replacingOccurrences(of:"'",with:"'\\''")+"'"
    }
    func review(_ summary:CommandSummary,op:String,rule:ToolRule)->String {
        let program=op=="agent" ? "/usr/bin/ssh-add":rule.program
        return "用户  "+description+"\n请求（脱敏）  "+summary.text+"\n执行  "+Self.quote(program)
    }
}

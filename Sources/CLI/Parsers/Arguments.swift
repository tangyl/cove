import Foundation

enum CommandAccess {
    case remember,once,deny
    var label:String{
        switch self {
        case .remember:return "可记住 · 需先批准"
        case .once:return "仅允许一次"
        case .deny:return "已拒绝 · 请检查凭据导出、连接设置或程序绑定。"
        }
    }
}

/// Inspection only. Execution and approval identities always use the original argv.
struct CommandArguments {
    private let argv:[String]
    var words:[String]{argv}
    private let options:Set<String>
    private let host:String?

    init(_ argv:[String],host:String?){
        self.argv=argv
        self.host=host
        options=Set(argv.prefix(while:{$0 != "--"}).compactMap{word in
            guard word.hasPrefix("-") else{return nil}
            let key=String(word.prefix(while:{$0 != "="}))
            return key.hasPrefix("--") ? key.lowercased():key
        })
    }

    // Recognize a command path only at the beginning, never by searching
    // arbitrary values for keywords. A new flag may be a switch or take one
    // value. Keep both possibilities until the command is unambiguous.
    func matches(_ root:String,_ actions:Set<String>)->Bool{
        var start=true,afterRoot=false,mayBeValue=false,flags=true
        for word in argv{
            if flags && word.hasPrefix("-"){
                if word=="--"{flags=false}
                mayBeValue=flags && !word.contains("=")
                continue
            }
            let lower=word.lowercased()
            if afterRoot && actions.contains(lower){return true}
            afterRoot=(start && lower==root) || (afterRoot && mayBeValue)
            start=start && mayBeValue
            if !start && !afterRoot{return false}
            mayBeValue=false
        }
        return false
    }

    func hasOption(_ names:Set<String>)->Bool{!options.isDisjoint(with:names)}

    private static func credentialKey(_ word:String)->Bool{
        let name=word.lowercased().replacingOccurrences(of:"-",with:"_")
        return ["token","password","credential","secret","access_key","apikey","api_key"].contains{ name.contains($0) }
    }

    var containsCredentialKey:Bool{argv.contains(where:Self.credentialKey)}
}

// Shared by the two hosting CLIs. Check explicit selectors even when using
// a custom alias. Only the non-secret host setting may be used for comparison.
extension CommandArguments {
    func blocksHostingRequest(for service:GitService)->Bool{
        if matches("auth",["token","git-credential","docker-helper","credential","dpop-gen"]){return true}
        if matches("config",["get"]) && containsCredentialKey{return true}
        let status=matches("auth",["status"])
        if status && hasOption(["--show-token"]){return true}
        for (i,word) in argv.enumerated(){
            if word=="--"{break}
            guard word.hasPrefix("-") else{continue}
            let flag=word.prefix(while:{$0 != "="})
            let repo=flag=="--repo" || word.hasPrefix("-R")
            var offset=word.hasPrefix("-R") ? 2:flag.count
            if status && !word.hasPrefix("--"){
                // In a short option cluster, -h (gh) or -F (glab) consumes
                // the remainder as data. The 't' in -Ftext is not -t.
                let takesValue:Character=service == .github ? "h":"F"
                let switches=flag.dropFirst().prefix(while:{$0 != takesValue})
                if switches.contains("t"){return true}
                guard service == .github,switches.count+1<flag.count else{continue}
                offset=switches.count+2
            }else if !repo && flag != "--host" && flag != "--hostname"{continue}
            let suffix=word.dropFirst(offset)
            let value:String
            if suffix.isEmpty{value=i+1<argv.count ? argv[i+1]:""}
            else{value=String(suffix.first=="=" ? suffix.dropFirst():suffix)}
            if repo {
                if repositoryOverridesHost(value,service){return true}
            }else if !sameHost(value){return true}
        }
        return false
    }

    private func sameHost(_ value:String)->Bool{
        guard let host,!host.isEmpty else{return false}
        return value.lowercased()==host.lowercased()
    }

    private func repositoryOverridesHost(_ value:String,_ service:GitService)->Bool{
        if value.contains("://"){
            guard let url=URLComponents(string:value),let target=url.host,
                  ["https","ssh"].contains(url.scheme?.lowercased()),url.port==nil else{return true}
            return !sameHost(target)
        }
        if let colon=value.firstIndex(of:":"){
            let target=value[..<colon].split(separator:"@").last
            return !sameHost(String(target ?? ""))
        }
        // GitLab permits group/subgroup/project with no host component.
        let pieces=value.split(separator:"/")
        if pieces.count>=3 && (service == .github || pieces[0].contains(".")){
            return !sameHost(String(pieces[0]))
        }
        return false
    }
}

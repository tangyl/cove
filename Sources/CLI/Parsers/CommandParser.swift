import Foundation

/// Built into the signed app. A parser sees argv and the public host setting,
/// never the bound token. Increment revision when changing authorization.
protocol CommandParser {
    var executable:String {get}
    var revision:Int {get}
    var auditCommands:Set<String> {get}
    var requiredProvider:String? {get}
    func environment(for args:[String])->[String:String]
    func auditArguments(_ args:[String])->[String]
    func parse(_ original:[String],host:String?)->CommandAccess
    func blocks(_ args:CommandArguments)->Bool
}

extension CommandParser {
    var requiredProvider:String?{nil}
    func environment(for args:[String])->[String:String]{[:]}
    func auditArguments(_ args:[String])->[String]{args}
    func parse(_ original:[String],host:String?=nil)->CommandAccess{
        guard original.allSatisfy(ExecCommand.displayable),
              !blocks(CommandArguments(original,host:host)) else{return .deny}
        return .remember
    }
}

enum CommandParsers {
    private static let builtins:[String:any CommandParser]={
        let plugins:[any CommandParser]=[GitHubParser(),GitLabParser(),AliyunParser(),AWSParser(),KubectlParser()]
        return Dictionary(uniqueKeysWithValues:plugins.map{($0.executable,$0)})
    }()
    static func lookup(_ executable:String)->(any CommandParser)?{
        builtins[URL(fileURLWithPath:executable).lastPathComponent.lowercased()]
    }

    /// Choose by the verified executable, never by a user-controlled alias.
    /// Other custom programs retain the original exact-command approval path.
    static func access(_ rule:ToolRule,op:String,args:[String],host:String?=nil)->CommandAccess{
        // Git remains outside Cove. Removing its parser must not turn an
        // existing binding into a generic program that receives a raw key.
        for path in [rule.program,rule.launcher].compactMap({$0}){
            if URL(fileURLWithPath:path).lastPathComponent.lowercased()=="git"{return .deny}
        }
        let parser=lookup(rule.program)
        if let launcher=rule.launcher.flatMap(lookup),launcher.executable != parser?.executable{return .deny}
        guard let parser else{return .remember}
        guard op=="exec" else{return .deny}
        return parser.parse(args,host:host)
    }
}

import Foundation

/// The journal and CLI diagnostic stream share this renderer. Only fixed
/// vocabulary may leave argv. Never try to identify secrets by their shape.
struct CommandSummary: Codable, Equatable {
    let text: String

    init(op: String, rule: ToolRule, args: [String]) {
        switch op {
        case "agent": text = "cove agent " + rule.alias
        case "run": text = "cove run " + rule.alias
        default:
            let program = URL(fileURLWithPath: rule.program).lastPathComponent
            let prefix = ToolRule.directAlias(rule.alias) ? "cove " + rule.alias :
                "cove exec " + rule.alias + " -- " + Caller.quote(program)
            text = prefix + Self.arguments(program: program, args: args)
        }
    }

    private static let valueOptions: Set<String> = [
        "--repo", "-R", "--hostname", "--host", "--header", "-H", "--field", "-F", "-f",
        "--raw-field", "--input", "--method", "-X", "--title", "-t", "--body", "-b",
        "--body-file", "--notes", "--notes-file", "--target", "--json", "--jq", "--limit",
        "--region", "--output", "--instance-ids", "--max-items", "--profile", "--token", "--password", "--secret", "--api-key"
    ]
    private static let switches: Set<String> = [
        "--help", "--version", "--draft", "--prerelease", "--latest", "--verify-tag",
        "--generate-notes", "--paginate", "--silent", "--dry-run", "--force", "--verbose", "--no-cli-pager"
    ]

    private static func arguments(program: String, args: [String]) -> String {
        guard !args.isEmpty else { return "" }
        guard let parser=CommandParsers.lookup(program) else{return " [隐藏 \(args.count) 项]"}
        let args=parser.auditArguments(args)
        let commands=parser.auditCommands
        var result = "", i = 0
        // Compare individual words: a single argument containing spaces is not
        // interchangeable with two distinct command words.
        for length in stride(from: min(3, args.count), through: 1, by: -1) {
            let prefix = args.prefix(length)
            guard prefix.allSatisfy({ !$0.isEmpty && !$0.contains(" ") }),
                  let known = commands.firstIndex(of: prefix.joined(separator: " ")) else { continue }
            result = " " + commands[known]
            i = length
            break
        }
        var hidden = 0
        func flush() {
            if hidden > 0 { result += " [隐藏 \(hidden) 项]"; hidden = 0 }
        }
        while i < args.count {
            let arg = args[i]
            guard i < 32, result.utf8.count < 384, arg != "--" else {
                hidden += args.count - i
                break
            }
            if let flag = switches.first(where: { $0 == arg }) {
                flush()
                result += " " + flag
            } else if let flag = valueOptions.first(where: { arg == $0 || arg.hasPrefix($0 + "=") }) {
                flush()
                result += " " + flag + " [隐藏]"
                if arg == flag && i + 1 < args.count { i += 1 }
            } else {
                hidden += 1
                // Unknown switches can take arbitrary data. Do not parse the tail.
                if arg.hasPrefix("-") { hidden += args.count - i - 1; break }
            }
            i += 1
        }
        flush()
        return result
    }
}

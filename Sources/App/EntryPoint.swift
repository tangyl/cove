import AppKit

#if !TESTING
@main struct EntryPoint {
    @MainActor static func main(){
        umask(0o077);signal(SIGPIPE,SIG_IGN)
        if CommandLine.arguments.count==3,CommandLine.arguments[1]=="--cove-kube-exec"{KubeTickets.helper(CommandLine.arguments[2])}
        if ProcessInfo.processInfo.environment["COVE_ASKPASS"]=="1"{Tools.askPass()}
        if ToolRule.validAlias(URL(fileURLWithPath:CommandLine.arguments[0]).lastPathComponent){Tools.cli()}
        if let arg=CommandLine.arguments.dropFirst().first,arg.hasPrefix("chrome-extension://") {
            guard arg==allowedExtension,NativeHost.edge() else{return}
            NativeHost.main()
        } else {CoveApp.main()}
    }
}
#endif

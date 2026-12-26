import Foundation

struct GitLabParser:CommandParser {
    let executable="glab",revision=2
    let auditCommands:Set<String>=[
        "version","--version","api","api user","api graphql","auth status","auth login","auth logout",
        "auth token","auth git-credential get","auth docker-helper get","config get","help","repo list",
        "repo clone","repo create","repo delete","repo fork","release list","release view","release create",
        "release delete","issue list","issue view","issue close","issue create","mr list","mr view","mr close",
        "mr create","mr merge","mr checkout","mr approve","ci run","ci view","ci status"
    ]
    func blocks(_ args:CommandArguments)->Bool{
        args.blocksHostingRequest(for:.gitlab)
    }
}

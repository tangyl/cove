import Foundation

struct GitHubParser:CommandParser {
    let executable="gh",revision=2
    let auditCommands:Set<String>=[
        "version","--version","api","api user","api graphql","auth status","auth login","auth logout",
        "auth git-credential get","auth token","config get","help","repo list","repo view","repo clone",
        "repo create","repo delete","repo fork","release list","release view","release create","release download",
        "release upload","release edit","release delete","issue list","issue view","issue close","issue create",
        "pr list","pr view","pr close","pr create","pr merge","pr checkout","pr review","workflow run",
        "workflow list","run list","run view","run download","secret set","secret list","secret delete"
    ]
    func blocks(_ args:CommandArguments)->Bool{
        args.blocksHostingRequest(for:.github)
    }
}

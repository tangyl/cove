import Foundation

@main struct ParserTests {
    static func main()throws{
        let aws=AWSParser(),gh=GitHubParser(),glab=GitLabParser(),ali=AliyunParser()
        let plugins:[any CommandParser]=[aws,gh,glab,ali]
        func expect(_ parser:any CommandParser,_ expected:CommandAccess,_ inputs:[[String]]){
            for words in inputs{
                precondition(parser.parse(words)==expected,"\(parser.executable) \(words)")
            }
        }
        for parser in plugins{
            let program="/usr/bin/"+parser.executable
            let rule=ToolRule(alias:"custom-name",program:program)
            precondition(parser.revision==2 && CommandParsers.lookup(program)?.executable==parser.executable)
            precondition(CommandParsers.access(rule,op:"run",args:[]) == .deny)
            let opaque=["new-command","--new-flag","带 空格","",String(repeating:"x",count:512)]
            expect(parser,.remember,[[],["--help"],opaque,Array(repeating:"x",count:90)])
            expect(parser,.deny,[["version\n"],["arg","\u{202E}"],["a\u{0000}b"]])
            precondition(CommandParsers.access(rule,op:"exec",args:opaque) == .remember)
            let summary=CommandSummary(op:"exec",rule:rule,args:opaque)
            precondition(summary.text=="cove custom-name [隐藏 5 项]")
        }
        let identity=["sts","get-caller-identity"],region=["--region","us-east-1"]
        let instance="i-0123456789abcdef0"
        expect(aws,.remember,[
            identity,region+identity+["--output=json","--no-cli-pager"],
            ["--no-cli-pager","--region=cn-north-1","ec2","describe-instances","--max-items","12"],
            ["configure","get","region"],["s3","cp","my file","s3://demo/example"],
            ["ec2","stop-instances","--instance-ids",instance],["ssm","get-parameter","--name","/test"],
            ["lambda","list-functions","--query","Functions[].FunctionName","--output","text"]
        ])
        expect(aws,.deny,[
            region+["configure","export-credentials"],["--region=us-east-1","--no-cli-pager","configure","export-credentials","--format","env"],
            ["--no-cli-pager","--region","eu-west-1","--query","example","configure","--output","json","export-credentials"],
            ["configure","get","aws_secret_access_key"],["configure","get","profile.demo.aws_session_token"],
            ["sts","assume-role"],["sts","get-session-token"],["iam","create-access-key"],
            ["ecr","get-login-password"],["sso","get-role-credentials"]
        ])
        for denied in [["--profile","work"],["--debug"],["--endpoint-url=https://other.invalid"],["--no-verify-ssl"],["--no-sign-request"]]{
            expect(aws,.deny,[denied+identity,identity+denied])
        }
        expect(gh,.remember,[
            ["repo","list","--limit=200","--json","name,visibility"],
            ["release","create","v1","--generate-notes","--draft"],
            ["pr","create","-t","修正搜索","--body","auth token"],["pr","merge","23","--squash"]
        ])
        precondition(gh.parse(["auth","status","-h","github.com"],host:"github.com") == .remember)
        precondition(gh.parse(["auth","status","-hother.invalid"],host:"github.com") == .deny)
        precondition(gh.parse(["auth","status","-ahgithub.com"],host:"github.com") == .remember)
        precondition(gh.parse(["auth","status","-ahother.invalid"],host:"github.com") == .deny)
        precondition(gh.parse(["auth","status","-athgithub.com"],host:"github.com") == .deny)
        expect(glab,.remember,[
            ["auth","status","-Ftext"],["auth","status","-aFtext"],
            ["mr","list","--all","--per-page","3"],["mr","close","42","-R","group/team/project"],
            ["ci","run","--branch","dev"],["issue","create","-t","auth","-d","token"]
        ])
        for tool in [gh as any CommandParser,glab]{
            expect(tool,.remember,[
                ["api","user"],["api","graphql","-f","query=query { viewer { login } }"],
                ["api","-X","GET","user"],["repo","list","--new-flag"],["auth","status"],
                ["issue","create","--title","auth git-credential get"],["config","get","editor"],
                ["repo","list","--","auth","token"],["api","user","-H","Accept: application/json"]
            ])
            expect(tool,.deny,[
                ["auth","token"],["auth","git-credential","get"],["auth","docker-helper","get"],
                ["--repo","org/demo","auth","token"],["auth","--","git-credential","get"],
                ["auth","status","-t"],["auth","status","-at"],["auth","status","--show-token=true"],
                ["auth","--show-token","status"],["--","auth","token"],["config","get","token"],
                ["api","user","--hostname=other.invalid"],["repo","list","--hostname","other.invalid"]
            ])
            precondition(tool.parse(["issue","view","13","--repo=other.host/org/repo"],host:"git.example.org") == .deny)
            precondition(tool.parse(["issue","list","-Rhttps://other.host/org/repo"],host:"git.example.org") == .deny)
            precondition(tool.parse(["issue","list","-R","git@git.example.org:org/repo"],host:"git.example.org") == .remember)
            precondition(tool.parse(["issue","list","-R","org/repo","--","--hostname=other.host"],host:"git.example.org") == .remember)
            precondition(tool.parse(["api","user","--hostname=git.example.org"],host:"git.example.org") == .remember)
            precondition(tool.parse(["api","--hostname","other.invalid","user"],host:"git.example.org") == .deny)
            precondition(tool.parse(["auth","status","--hostname","git.example.org","-t"],host:"git.example.org") == .deny)
        }
        expect(ali,.remember,[
            ["sts","GetCallerIdentity"],["ecs","DescribeInstances","--PageSize=25","--RegionId","cn-hangzhou"],
            ["ecs","StopInstance","--InstanceId","i-123"],["oss","cp","报告 1.pdf","oss://bucket/dest"],
            ["ram","ListUsers","--cli-query","Users.User[].UserName"],["configure","list"]
        ])
        expect(ali,.deny,[
            ["sts","AssumeRole"],["configure","get"],["--region","cn-test","configure","get"],
            ["ram","CreateAccessKey"],["STS","AssumeRoleWithOIDC"],
            ["sts","GetCallerIdentity","--profile=demo"],["sts","GetCallerIdentity","--endpoint","test.invalid"]
        ])
        print("PASS four native proxies, new commands, write operations, option positions, host checks, credential guards and audit redaction")

        let dir=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        // Test approval and environment assembly offline, without an AWS account.
        let folder=URL(fileURLWithPath:dir).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer{try? FileManager.default.removeItem(at:folder)}
        let fixture=folder.appendingPathComponent("aws")
        try FileManager.default.copyItem(at:URL(fileURLWithPath:"/usr/bin/true"),to:fixture)
        var rule=ToolRule(alias:"cloud-demo",project:dir,program:fixture.path,digest:try ToolRule.checksum(fixture.path),allowExec:true)
        let api=Credential(provider:"AWS",region:"us-east-1",identifier:"fixture-id",token:"fixture-session",expires:Int(Date().timeIntervalSince1970)+600)
        let row=Row(id:"fixture",title:"sample",secret:"fixture-secret",kind:"API Key",credential:api,tool:rule)
        let args=region+["ec2","describe-instances","--instance-ids",instance]
        let request=ExecCommand(alias:rule.alias,argv:["aws"]+args)
        let grant=try ExecGrant(request,row,rule,cwd:dir)
        precondition(grant.arguments==request.argv)
        precondition(grant.environment["AWS_ACCESS_KEY_ID"]==api.identifier && grant.environment["AWS_SECRET_ACCESS_KEY"]==row.secret)
        precondition(grant.environment["AWS_SESSION_TOKEN"]==api.token && grant.environment["AWS_REGION"]==api.region)
        precondition(grant.environment["AWS_EC2_METADATA_DISABLED"]=="true" && grant.environment["AWS_PAGER"]=="")
        let summary=CommandSummary(op:"exec",rule:rule,args:args).text
        precondition(summary.contains("ec2 describe-instances") && !summary.contains(instance) && !summary.contains(api.region))
        var other=row;other.credential?.provider="阿里云"
        precondition(request.issue(other,rule) != nil)
        for forbidden in [["configure","export-credentials"],["sts","assume-role"],identity+["--debug"]]{
            let cmd=ExecCommand(alias:rule.alias,argv:["aws"]+forbidden)
            precondition((try? ExecGrant(cmd,row,rule,cwd:dir))==nil)
        }
        print("PASS AWS template, regions, isolated environment, original argv, redacted audit and denied handoff")
        rule.program="/opt/homebrew/bin/gh"
        precondition(CommandParsers.access(rule,op:"exec",args:["auth","git-credential","get"]) == .deny)
        rule.launcher="/usr/local/bin/glab"
        precondition(CommandParsers.access(rule,op:"exec",args:["version"]) == .deny)
        rule.launcher=nil;rule.program="/usr/local/bin/other-cli"
        precondition(CommandParsers.access(rule,op:"exec",args:["repo","list"]) == .remember)
        rule.launcher="/usr/local/bin/git"
        precondition(CommandParsers.access(rule,op:"exec",args:[]) == .deny)
        rule.launcher=nil
        rule.program="/opt/homebrew/bin/git"
        precondition(CommandParsers.lookup(rule.program)==nil)
        precondition(CommandParsers.access(rule,op:"exec",args:[]) == .deny)
        precondition(CommandParsers.access(rule,op:"run",args:[]) == .deny)
        print("PASS selection by binary, launcher mismatch, unrecognized custom CLI, no Git credential injection")

        let entry=try ApprovalEntry(row:row,rule:row.tool!,op:"exec",args:identity,paths:["/bin/zsh"],scope:.permanent)
        var legacy=try JSONSerialization.jsonObject(with:JSONEncoder().encode(entry)) as! [String:Any]
        legacy["parserRevision"]=1
        let restored=try JSONDecoder().decode(ApprovalEntry.self,from:JSONSerialization.data(withJSONObject:legacy))
        var book=ApprovalBook()
        book.remember(restored)
        book.prune([row])
        precondition(book.grants.isEmpty && book.events.first?.outcome == .revoked)
        legacy.removeValue(forKey:"parserRevision")
        let preParser=try JSONDecoder().decode(ApprovalEntry.self,from:JSONSerialization.data(withJSONObject:legacy))
        book.remember(preParser)
        book.prune([row])
        precondition(book.grants.isEmpty)
        let raw=region+["ec2","stop-instances","--instance-ids",instance]
        func exact(_ words:[String],_ source:String="/bin/zsh")throws->ApprovalEntry{
            try ApprovalEntry(row:row,rule:row.tool!,op:"exec",args:words,paths:[source],scope:.permanent)
        }
        let approved=try exact(raw)
        book.remember(approved)
        book.prune([row])
        precondition(book.match(approved) == .permanent)
        for different in try [exact(Array(raw.dropFirst(2))+region),exact(raw+["--force"]),exact(raw,"/bin/bash"),
                              exact(region+["ec2","stop-instances","--instance-ids","i-00000000000000000"])]{
            precondition(book.match(different)==nil)
        }
        print("PASS old parser grants retired, remembered write matches only original arguments, order and source")
    }
}

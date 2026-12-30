import Foundation

struct AWSParser:CommandParser {
    let executable="aws",revision=2
    let requiredProvider:String?="AWS"
    let auditCommands:Set<String>=[
        "--version","sts get-caller-identity","iam get-user","iam list-users","s3 ls","s3api list-buckets",
        "ec2 describe-regions","ec2 describe-instances","ec2 start-instances","ec2 stop-instances",
        "ec2 reboot-instances","lambda list-functions","rds describe-db-instances","eks list-clusters",
        "configure","configure get","configure export-credentials","sts assume-role","sts get-session-token",
        "iam create-access-key","secretsmanager get-secret-value","ssm get-parameter","ecr get-login-password",
        "ec2 terminate-instances","s3 cp","s3 sync","s3 rm"
    ]
    private static let globals=["--region","--output","--no-cli-pager"]
    func blocks(_ args:CommandArguments)->Bool{
        args.matches("configure",["export-credentials"]) ||
        (args.matches("configure",["get"]) && args.containsCredentialKey) ||
        args.matches("sts",["assume-role","assume-role-with-saml","assume-role-with-web-identity",
                            "get-session-token","get-federation-token"]) ||
        args.matches("iam",["create-access-key","create-service-specific-credential","reset-service-specific-credential"]) ||
        args.matches("eks",["get-token"]) ||
        args.matches("sso",["get-role-credentials"]) ||
        args.matches("ecr",["get-login","get-login-password","get-authorization-token"]) ||
        args.matches("ecr-public",["get-login-password","get-authorization-token"]) ||
        args.matches("codeartifact",["get-authorization-token","login"]) ||
        args.hasOption(["--profile","--debug","--endpoint-url","--no-verify-ssl","--ca-bundle","--no-sign-request","--cli-auto-prompt"])
    }

    // AWS accepts global options before the service. Move only those complete
    // options for redaction, never for execution or grants.
    func auditArguments(_ args:[String])->[String]{
        var i=0
        while i<args.count && i<6{
            let parts=args[i].split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard let first=parts.first,Self.globals.contains(String(first)) else{break}
            i += first=="--no-cli-pager" || parts.count==2 ? 1:2
        }
        guard i>0,i<args.count else{return args}
        return Array(args.dropFirst(i))+args.prefix(i)
    }

    func environment(for args:[String])->[String:String]{
        ["AWS_PAGER":"","AWS_CLI_AUTO_PROMPT":"off","AWS_EC2_METADATA_DISABLED":"true",
         "AWS_IGNORE_CONFIGURED_ENDPOINT_URLS":"true","AWS_CONFIG_FILE":"/dev/null",
         "AWS_SHARED_CREDENTIALS_FILE":"/dev/null"]
    }
}

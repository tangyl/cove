import Foundation

struct AliyunParser:CommandParser {
    let executable="aliyun",revision=2
    let requiredProvider:String?="阿里云"
    let auditCommands:Set<String>=[
        "version","help","sts","sts GetCallerIdentity","sts AssumeRole","ecs DescribeInstances",
        "ecs StartInstance","ecs StopInstance","ram ListUsers","ram CreateAccessKey",
        "oss ls","oss cp","oss rm","oss sync","configure","configure get","configure list"
    ]
    func blocks(_ args:CommandArguments)->Bool{
        args.matches("configure",["get","export","export-credentials"]) ||
        args.matches("sts",["assumerole","assumerolewithoidc","assumerolewithsaml","getsessiontoken"]) ||
        args.matches("ram",["createaccesskey"]) ||
        args.hasOption(["--profile","-p","--config-path","--endpoint","-e","--skip-secure-verify","--debug",
                        "--access-key-id","--access-key-secret","--sts-token","--bearer-token"])
    }
}

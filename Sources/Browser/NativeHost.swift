import AppKit
import Security

enum NativeHost {
    static func edge()->Bool {
        var code:SecCode?,req:SecRequirement?
        let attributes = [kSecGuestAttributePid as String:NSNumber(value:getppid())] as CFDictionary
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"UBF8T346G9\" and identifier \"com.microsoft.edgemac\""
        guard SecCodeCopyGuestWithAttributes(nil,attributes,[],&code) == errSecSuccess,let code,
              SecRequirementCreateWithString(requirement as CFString,[],&req) == errSecSuccess,let req else {return false}
        return SecCodeCheckValidity(code,[],req) == errSecSuccess
    }
    static func main(){
        alarm(180)
        let input=FileHandle.standardInput,output=FileHandle.standardOutput
        do{
            let request=try PipeIO.read(input,limit:32768)
            guard let origin=request["origin"],origin=="ping" || httpsOrigin(origin)==origin else{throw LinkError.refused}
            let op=request["action"] ?? "fill"
            guard ["fill","prepare","save","locate","edit","accounts","editAccount"].contains(op),origin != "ping" || op=="fill" else{throw LinkError.refused}
            let peer=try LocalLink.link()
            defer{try? peer.close()}
            var message=["origin":origin,"action":op]
            if op=="accounts"{message["offset"]=request["offset"]}
            if op=="editAccount"{message["choice"]=request["choice"]}
            if op=="save" {
                guard let submission=BrowserSubmission(request) else{throw LinkError.refused}
                message["account"]=submission.account
                message["password"]=submission.password
            }
            try PipeIO.send(message,peer)
            let result=try PipeIO.read(peer,limit:65536)
            guard edge() else{return}
            try PipeIO.send(result,output)
            if (op=="prepare" && result["password"] != nil) || (op=="save" && result["status"]=="ready") {
                alarm(180)
                let confirm=try PipeIO.read(input)
                guard confirm["origin"]==origin,confirm["action"]=="confirm",edge() else{return}
                alarm(160)
                try PipeIO.send(["origin":origin,"action":"confirm"],peer)
                try PipeIO.send(PipeIO.read(peer,limit:65536),output)
            }
        } catch {try? PipeIO.send(["error":"请先启动新版 Cove 并解锁 KDBX 密码库。"],output)}
    }
}

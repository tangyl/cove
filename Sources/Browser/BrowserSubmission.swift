import AppKit

// An explicit save request is independent of the existing fill/prepare flow.
// Nothing in the reply to Edge may disclose the saved password.
struct BrowserSubmission {
    let account: String
    let password: String

    static func validAccount(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 512 && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        !name.uppercased().contains("{REF:") &&
        !name.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) ||
            $0.properties.generalCategory == .format ||
            $0.properties.generalCategory == .lineSeparator ||
            $0.properties.generalCategory == .paragraphSeparator
        }
    }

    init?(_ message: Msg) {
        guard message["action"] == "save", let origin = message["origin"],
              origin.utf8.count < 270, httpsOrigin(origin) == origin,
              let account = message["account"], let password = message["password"],
              account.isEmpty || Self.validAccount(account),
              !password.isEmpty, password.utf8.count <= 4096,
              !password.uppercased().contains("{REF:"),
              !password.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        self.account = account
        self.password = password
    }

    static func matches(_ rows: [Row], origin: String, account: String) -> [Row] {
        rows.filter {
            BrowserPolicy.matches($0, origin, prepare: true) &&
            BrowserPolicy.account($0, rows)?.utf8.elementsEqual(account.utf8) == true
        }
    }
}

extension BrowserSubmission {
    @MainActor static func menu(_ list:[Row],all:[Row])->NSPopUpButton{
        let menu=NSPopUpButton(frame:.init(x:0,y:0,width:360,height:28))
        for (index,row) in list.enumerated(){
            let name=Caller.safe(BrowserPolicy.account(row,all) ?? "")+" · "+Caller.safe(row.label)
            menu.addItem(withTitle:"\(index+1). "+name.replacingOccurrences(of:"\n",with:" "))
        }
        return menu
    }
}

extension Library {
    /// The only source of a password sent *to* the page by the prepare
    /// flow is this local form. It never consults any existing login.
    func browserInput(_ origin:String,submission:BrowserSubmission?,
                      ask:(String,String,NSView?,String)async->Bool)async->BrowserSubmission?{
        var user:String
        let secret:String
        if let submission{
            user=submission.account
            secret=submission.password
            if user.isEmpty{
                let field=NSTextField(frame:.init(x:0,y:0,width:350,height:26))
                field.placeholderString="账号或邮箱"
                guard await ask("补充登录账号","网页没有明确的账号框。请填写本次登录的账号。",field,"继续") else{return nil}
                user=field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            }
        }else{
            let panel=NSView(frame:.init(x:0,y:0,width:360,height:112))
            let name=NSTextField(frame:.init(x:0,y:78,width:360,height:26))
            name.placeholderString="账号或邮箱"
            let pw=NSSecureTextField(frame:.init(x:0,y:42,width:360,height:26))
            pw.placeholderString="新密码"
            defer{pw.stringValue=""}
            let generate=NSButton(checkboxWithTitle:"生成 24 位随机密码",target:nil,action:nil)
            generate.frame = .init(x:0,y:4,width:350,height:30)
            for v in [name,pw,generate] as [NSView]{panel.addSubview(v)}
            guard await ask("为网站准备登录信息","只填入当前网页。提交后请再次确认保存。",panel,"填到当前页") else{return nil}
            user=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            let chars=Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%+-_")
            secret=generate.state == .on ? String((0..<24).map{_ in chars.randomElement()!}):pw.stringValue
        }
        guard BrowserSubmission.validAccount(user) else{return nil}
        return BrowserSubmission(["action":"save","origin":origin,"account":user,"password":secret])
    }
}

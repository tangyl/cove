import AppKit

extension Library {
    /// Only the native panel ever handles the PIN. No verification result or
    /// PIN crosses the Edge connection, only the ordinary fill/save response.
    func browserPIN(_ origin:String,_ peer:FileHandle,reason:String,current:()->Bool)async throws->String{
        guard usingPIN,let file else{throw PINIssue.unavailable}
        let token=session
        func live()->Bool{
            current() && token==session && self.file==file && usingPIN && edgeActive &&
            browserInFront && !paused(.browser) && !Task.isCancelled && LocalLink.waiting(peer)
        }
        var hint=reason
        while live(){
            let field=NSSecureTextField(frame:NSMakeRect(0,0,380,26))
            field.placeholderString="输入本机 PIN"
            let ok=await browserPrompt("用 PIN 验证本次请求",origin:origin,vault:Caller.safe(file.lastPathComponent),
                                       info:hint,view:field,action:"验证",connection:peer)
            let input=field.stringValue
            field.stringValue=""
            guard ok,live() else{throw CancellationError()}
            if input.isEmpty{continue}
            do{
                let pw=try await validatePIN(input)
                guard live() else{throw PINIssue.changed}
                return pw
            }catch PINIssue.denied(let count){
                hint=reason+"\n"+PINIssue.denied(count).message
            }
        }
        throw PINIssue.changed
    }
}

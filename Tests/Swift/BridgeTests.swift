import Foundation
@main struct BrowserTests {
 @MainActor static func main()throws{
    umask(0o077);signal(SIGPIPE,SIG_IGN);alarm(10)
    if CommandLine.arguments.count==2 {
        let h=try LocalLink.link(URL(fileURLWithPath:CommandLine.arguments[1]))
        try PipeIO.send(["origin":"https://login.example.org","action":"prepare"],h)
        let r=try PipeIO.read(h)
        precondition(r["password"]=="fictional")
        try PipeIO.send(["origin":"https://login.example.org","action":"confirm"],h)
        let answer=try PipeIO.read(h)
        precondition(answer["status"]=="saved")
        return
    }
    var a=Row(id:"abc",title:"test",user:"demo",secret:"fictional",url:"https://login.example.org/path",links:["https://git.example.org/"])
    let b=Row(id:"def",title:"other",user:"other",secret:"{REF:P@I:abc}",url:"https://jira.example.org",ref:a.id)
    precondition(BrowserPolicy.matches(a,"https://git.example.org"))
    precondition(!BrowserPolicy.matches(a,"https://git.example.org.example.com"))
    precondition(!BrowserPolicy.matches(a,"https://git.example.org:8443"))
    precondition(!BrowserPolicy.matches(a,"http://git.example.org"))
    precondition(BrowserPolicy.source(b,[a,b])?.id==a.id)
    var ldap=a
    ldap.loginDomains=LoginDomains(include:["*.example.org","*.corp.example.net"],exclude:["blocked.example.org","*.sandbox.example.org"])
    precondition(ldap.loginDomains!.valid)
    for host in ["id.example.org","a.b.example.org","a.corp.example.net"]{
        precondition(BrowserPolicy.matches(ldap,"https://"+host))
        precondition(!BrowserPolicy.matches(ldap,"https://"+host,prepare:true))
    }
    precondition(BrowserPolicy.matches(ldap,"https://git.example.org",prepare:true))
    for bad in ["https://example.org","https://notexample.org","https://x.example.org.evil.test","https://x.example.org:8443","http://x.example.org","https://.example.org","https://x..example.org","https://x.example.org@evil.test","https://blocked.example.org","https://a.sandbox.example.org","https://x.example.org."]{
        precondition(!BrowserPolicy.matches(ldap,bad),bad)
    }
    for bad in ["*.com","*.co.uk","*.github.io","*.127.0.0.1","*.*.example.org","*.example.org/path","*.example.org:443","*.example.org.","example.org","*.a_1.org"]{
        precondition(!LoginDomains.validPattern(bad),bad)
    }
    var direct=b
    direct.url="https://id.example.org"
    let lib=Library()
    let site="https://id.example.org"
    let request:Msg=["origin":site,"action":"save","account":"demo","password":"fictional"]
    precondition(BrowserSubmission(request)?.account=="demo")
    precondition(BrowserSubmission(request)?.password=="fictional")
    func changing(_ key:String,_ value:String?) -> BrowserSubmission? {
        var copy=request
        copy[key]=value
        return BrowserSubmission(copy)
    }
    precondition(changing("account","") != nil)
    for key in request.keys {precondition(changing(key,nil)==nil)}
    for origin in ["http://id.example.org",site+"/path",site+"?query","https://user@id.example.org","ping"] {
        precondition(changing("origin",origin)==nil)
    }
    for account in [" demo ","\u{202e}fake","demo\n","{ref:u@i:abc}",String(repeating:"张",count:171)] {
        precondition(changing("account",account)==nil)
    }
    for password in ["","demo\0","{REF:P@I:abc}",String(repeating:"x",count:4097)] {
        precondition(changing("password",password)==nil)
    }
    precondition(changing("action","prepare")==nil)
    precondition(changing("password",String(repeating:"x",count:4096)) != nil)
    precondition(BrowserSubmission.matches([ldap],origin:site,account:a.user).isEmpty)
    precondition(BrowserSubmission.matches([ldap],origin:"https://git.example.org",account:a.user).first?.id==a.id)
    precondition(BrowserSubmission.matches([ldap],origin:"https://git.example.org",account:"DEMO").isEmpty)
    print("PASS explicit browser save request, exact username, no wildcard updates, invalid references and controls rejected")
    lib.rows=[ldap,direct,Row(id:"fake",title:site,url:site+".evil.test")]
    precondition(lib.locateWebsite(site,edit:true)["error"] != nil && lib.query.isEmpty)
    precondition(lib.popupAccounts(site)["accounts"]==nil)
    lib.opened=true
    let response=lib.popupAccounts(site)
    let choices=try JSONDecoder().decode([Msg].self,from:Data(response["accounts"]!.utf8))
    precondition(choices.map{$0["match"]!}==["精确","泛域名"] && lib.query.isEmpty)
    precondition(choices.allSatisfy{Set($0.keys)==["title","user","choice","match"]})
    precondition(!response["accounts"]!.contains("fictional"))
    precondition(lib.locateWebsite("https://git.example.org",edit:true,choice:choices[0]["choice"])["error"] != nil)
    let key=choices[1]["choice"]!
    precondition(lib.locateWebsite(site,edit:true,choice:key)["status"]=="located" && lib.draft?.id==ldap.id && lib.chosen==ldap.id)
    lib.draft=nil
    precondition(lib.locateWebsite(site,edit:true,choice:key)["error"] != nil)
    _=lib.popupAccounts(site)
    let staleKey=lib.popupChoices.keys.first!
    lib.rows.reverse()
    precondition(lib.locateWebsite(site,edit:true,choice:staleKey)["error"] != nil)
    lib.rows.reverse()
    lib.filter("all")
    print("PASS popup metadata only, select second account, wrong origin, replay and stale choice refused")
    lib.query="A.CORP.EXAMPLE.NET demo"
    precondition(lib.filtered.map{$0.id}==[ldap.id])
    lib.query="https://a.corp.example.net:443/login?x=y"
    precondition(lib.filtered.map{$0.id}==[ldap.id])
    for token in ["blocked.example.org","x.sandbox.example.org","http://a.corp.example.net","a.corp.example.net:8443","a.corp.example.net.evil.test"]{
        lib.query=token
        precondition(lib.filtered.isEmpty,token)
    }
    precondition(lib.locateWebsite(site,edit:true)==["status":"located"])
    precondition(lib.filtered.map{$0.id}==[direct.id,ldap.id] && lib.draft==nil && lib.selected?.id==direct.id)
    let alternateSite="https://a.corp.example.net"
    precondition(lib.locateWebsite(alternateSite,edit:false)==["status":"located"] && lib.draft==nil)
    precondition(lib.locateWebsite(alternateSite,edit:true)==["status":"located"] && lib.draft?.id==ldap.id)
    precondition(lib.locateWebsite(site,edit:false)["error"] != nil && lib.draft?.id==ldap.id && lib.query==alternateSite)
    lib.draft=nil;lib.query="demo"
    precondition(lib.locatedOrigin==nil && lib.filtered.count==1)
    print("PASS private locate, single edit, exact-first selection, draft safety, reverse domain search")
    var gone=a;gone.id="gone";gone.url=direct.url;gone.bin=true
    var expired=gone;expired.id="expired";expired.bin=false;expired.expired=true
    var empty=direct;empty.id="empty";empty.ref="";empty.secret=""
    let sample=[ldap,gone,expired,empty,direct]
    precondition(BrowserSubmission.matches(sample,origin:site,account:a.user).isEmpty)
    precondition(BrowserSubmission.matches(sample,origin:site,account:b.user).map{$0.id}==[empty.id,direct.id])
    let options=FillOption.options(sample,all:sample,origin:direct.url)
    precondition(options.map{$0.id}==[direct.id,ldap.id])
    precondition(options[0].pattern==nil && options[1].pattern=="*.example.org")
    precondition(!String(describing:options).contains("fictional"))
    print("PASS fill options, explicit URL before wildcard, invalid accounts hidden, no passwords")
    func automatic(_ rows:[Row],_ origin:String)->String?{
        FillOption.directID(FillOption.options(rows,all:rows,origin:origin))
    }
    precondition(automatic([],direct.url)==nil)
    precondition(automatic([a],"https://login.example.org")==a.id)
    precondition(automatic([a],"https://git.example.org")==a.id)
    precondition(automatic([ldap],direct.url)==nil)
    precondition(automatic(sample,direct.url)==nil)
    precondition(automatic([a,direct,gone,expired,empty],direct.url)==direct.id)
    precondition(automatic([direct],direct.url)==nil)
    var second=direct;second.id="second"
    precondition(automatic([a,direct,second],direct.url)==nil)
    precondition(automatic([a],"https://login.example.org:8443")==nil)
    precondition(automatic([a],"http://login.example.org")==nil)
    print("PASS single exact URL and additional URL skip picker, wildcard and multiple accounts require picker, invalid matches excluded")
    ldap.loginDomains?.exclude.append("git.example.org")
    precondition(!BrowserPolicy.matches(ldap,"https://git.example.org"))
    ldap.expired=true;precondition(!BrowserPolicy.matches(ldap,"https://id.example.org"))
    ldap.expired=false;ldap.bin=true;precondition(!BrowserPolicy.matches(ldap,"https://id.example.org"))
    ldap.bin=false;ldap.kind="API Key";precondition(!BrowserPolicy.matches(ldap,"https://id.example.org"))
    print("PASS multiple wildcard domains, depth, public suffix, exclusions, ports, origin and exact-only updates")
    a.kind="API Key";precondition(BrowserPolicy.source(b,[a,b])==nil)
    a.kind="登录";a.bin=true;precondition(BrowserPolicy.source(b,[a,b])==nil)
    a.bin=false;a.expired=true;precondition(BrowserPolicy.source(b,[a,b])==nil)
    a.expired=false;a.ref=b.id;precondition(BrowserPolicy.source(b,[a,b])==nil)
    let folder=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent()
    let url=folder.appendingPathComponent("cove-test.sock")
    defer{try? FileManager.default.removeItem(at:url)}
    try LocalLink.start(url){ h in
        do{
            let start=try PipeIO.read(h)
            guard start["action"]=="prepare" else{return}
            try PipeIO.send(["password":"fictional"],h)
            let confirm=try PipeIO.read(h)
            guard confirm["action"]=="confirm",confirm["origin"]==start["origin"] else{return}
            try PipeIO.send(["status":"saved"],h)
        }catch{return}
    }
    let p=Process();p.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);p.arguments=[url.path];try p.run();p.waitUntilExit()
    precondition(p.terminationStatus==0)
    print("PASS peer verification, native frames, exact origins, links and reference exclusions")
 }
}

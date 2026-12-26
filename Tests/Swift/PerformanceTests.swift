import Foundation

// In-memory fixture only. Each step reads the data required by the list and detail panes.
@main struct ListPerformanceTests {
    @MainActor static func main() {
        let m=Library()
        m.file=nil
        m.groups=[Folder(id:"g",name:"Team")]
        m.rows=(0..<2000).map { i in
            Row(id:String(i),group:"g",title:"Portal \(i)",user:"person\(i%100)",url:"https://login\(i).team\(i%100).example",tags:["demo\(i%12)"],star:i%5==0)
        }
        var checksum=0
        func readPanes(){
            checksum += m.buckets.count + m.visible.count + (Int(m.selected?.id ?? "") ?? 0) + m.tags.count
        }
        func measure(_ name:String, _ repetitions:Int, _ run:(Int)->Void) {
            let start=ProcessInfo.processInfo.systemUptime
            for i in 0..<repetitions {run(i)}
            let ms=(ProcessInfo.processInfo.systemUptime-start)*1000/Double(repetitions)
            print(name, String(format:"%.4f ms/action",ms))
        }
        print("2000 rows, 100 domains, 100 accounts")
        measure("first search",1){_ in m.query="person1";readPanes()}
        precondition(m.visible.count==220)
        let terms=["p","pe","per","pers","perso","person","person1","person12"]
        measure("type",16){i in m.query=terms[i%terms.count];readPanes()}
        precondition(m.visible.count==20)
        _=DomainRules.shared.domain("warmup.example")
        measure("group",1){_ in m.filter("domain");readPanes()}
        precondition(m.buckets.count==100)
        measure("next in domain",12){_ in m.move(1);readPanes()}
        measure("account",1){_ in m.filter("account");readPanes()}
        precondition(m.buckets.count==100)
        measure("next in account",12){_ in m.move(1);readPanes()}
        print("checksum",checksum)
        checkCache(m)
    }
}

extension ListPerformanceTests {
    @MainActor static func checkCache(_ m:Library){
        m.filter("all")
        m.groups=[Folder(id:"g",name:"项目")]
        let hidden="unsearchable"
        let rules=LoginDomains(include:["*.demo.example"],exclude:["no.demo.example"])
        let member=FileInfo(id:"item",name:hidden,size:4,digest:"000",version:1)
        let field=CredentialField(name:"DEMO_KEY",value:hidden)
        m.rows=[
            Row(id:"x",group:"g",title:"Alpha",user:"account",secret:hidden,url:"https://a.demo.example",tags:["one","Favorite"],star:true,otp:hidden,loginDomains:rules),
            Row(id:"y",group:"g",user:"{REF:U@I:X}",secret:hidden,url:"https://b.demo.example",ref:"x"),
            Row(id:"n",notes:hidden,kind:"安全笔记",guarded:true),
            Row(id:"f",kind:"文件",isolated:true,guarded:true,attachments:[member]),
            Row(id:"c",secret:hidden,kind:"API Key",credential:Credential(provider:"自定义",fields:[field])),
            Row(id:"s",kind:"服务器",server:ServerInfo(address:"Box.Example.")),
            Row(id:"t",tags:["gone"],star:true,bin:true)
        ]
        precondition(m.summary.total==6 && m.summary.trash==1 && m.summary.stars==1 && m.summary.isolated==1 && m.tags==["one"])
        precondition(m.serverAccounts("box.example").first?.id=="s")
        m.query=hidden
        precondition(m.visible.isEmpty && m.selected==nil)
        m.rows[2].guarded=false
        precondition(m.visible.map(\.id)==["n"])
        m.rows[3].guarded=false
        precondition(m.visible.map(\.id)==["n","f"])
        m.query="项目 accOUNT"
        precondition(m.visible.map(\.id)==["x","y"])
        m.groups[0]=Folder(id:"g",name:"团队")
        precondition(m.visible.isEmpty)
        m.rows[0].user="other"
        m.query="团队 other"
        precondition(m.visible.map(\.id)==["x","y"])
        m.query="no.demo.example"
        precondition(m.visible.isEmpty)
        m.query="z.demo.example"
        precondition(m.selected?.id=="x")
        m.locatedOrigin="https://b.demo.example"
        precondition(m.visible.map(\.id)==["y","x"])
        m.filter("domain")
        precondition(m.buckets.count==1 && m.visible.count==2)
        m.rows[1].url="https://abc.example"
        precondition(m.buckets.count==2)
        m.bucketOrder=["demo.example":0,"abc.example":1]
        precondition(m.visible.map(\.id)==["x","y"])
        m.chosen="y"
        precondition(m.selected?.id=="y")
        m.collapsed.insert("abc.example")
        precondition(m.selected?.id=="x" && m.position("y")==nil)
        m.collapsed.removeAll()
        precondition(m.selected?.id=="y")
        m.filter("account")
        precondition(m.buckets.first?.id=="other")
        m.rows[0].bin=true
        precondition(m.summary.total==5 && m.summary.trash==2 && m.summary.stars==0 && m.tags.isEmpty)
        precondition(m.buckets.first?.id=="" && m.resolved(m.rows[1])==nil)
        m.filter("due")
        precondition(m.visible.isEmpty)
        m.rows[4].credential?.expires=Int(Date().timeIntervalSince1970)+80
        precondition(m.visible.first?.id=="c" && m.summary.due==1)
        m.refreshReminders(now:m.summary.nextChange)
        precondition(m.listCache.filtered==nil && m.listCache.summary==nil)
        m.filter("all")
        m.query="demo"
        _=m.visible
        precondition(!m.listCache.documents.isEmpty)
        m.lock()
        precondition(m.listCache.documents.isEmpty && m.visible.isEmpty && m.tags.isEmpty && m.selected==nil)
        print("PASS search privacy, groups, edits, references, domain exclusions, reminders, selection, lock")
    }
}

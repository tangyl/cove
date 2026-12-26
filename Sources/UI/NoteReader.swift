import SwiftUI

struct MarkdownBody:View {
    let text:String
    var body:some View{
        VStack(alignment:.leading,spacing:7){
            ForEach(Array(text.components(separatedBy:"\n").enumerated()),id:\.offset){_,line in
                let prefix=["### ","## ","# ","- ","* "].first(where:{line.hasPrefix($0)}) ?? ""
                let content=(prefix=="- " || prefix=="* " ? "• ":"")+String(line.dropFirst(prefix.count))
                let rich=(try? AttributedString(markdown:content,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(content)
                Text(rich).font(prefix=="# " ? .title2.bold():prefix.hasPrefix("#") ? .headline:.body)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled).environment(\.openURL,OpenURLAction{_ in .discarded})
    }
}
struct NoteReader:View {
    @ObservedObject var m:Library
    let r:Row
    @State private var history=false
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            HStack{
                Button(r.pinned==true ? "取消置顶":"置顶"){var changed=r;changed.pinned = !(r.pinned==true);m.perform("edit",row:changed)}
                Button("历史版本"){history=true}.disabled(r.history==0 || m.savingChanges)
                Spacer()
                Button("复制正文"){m.copy(r.notes)}
            }
            MarkdownBody(text:r.notes)
        }.sheet(isPresented:$history){NoteHistory(m:m,r:r)}
    }
}
struct NoteHistory:View {
    @ObservedObject var m:Library
    let r:Row
    @Environment(\.dismiss) var dismiss
    @State private var versions=[Revision]()
    @State private var status="正在读取历史版本…"
    @State private var index=0
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack{Text("笔记历史").font(.title2.bold());Spacer();Button("关闭"){dismiss()}}
            if versions.isEmpty {Text(status)}
            else{
                Picker("版本",selection:$index){ForEach(versions.indices,id:\.self){i in
                    Text((ISO8601DateFormatter.fraction.date(from:versions[i].date)?.formatted() ?? "")+" · "+versions[i].title).tag(i)
                }}
                ScrollView{Text(versions[index].notes).frame(maxWidth:.infinity,alignment:.leading)}
                Button("恢复标题和正文，保留当前版本"){
                    guard m.selected==r else{return}
                    var restored=r;restored.notes=versions[index].notes;restored.title=versions[index].title
                    m.perform("edit",row:restored);dismiss()
                }.buttonStyle(.borderedProminent).disabled(m.stale || m.savingChanges)
            }
        }.padding(24).frame(width:580,height:440)
        .task{
            guard let worker=m.workerURL,let bytes=m.bytes else{return}
            let request=Request(op:"history",password:m.password,blob:bytes,ids:[r.id])
            let result=await Task.detached{try? Store.run(request,worker:worker)}.value
            guard !Task.isCancelled,m.opened,m.selected==r else{return}
            versions=result?.revisions ?? [];status=result==nil ? "历史读取失败":"暂无历史版本"
        }
    }
}

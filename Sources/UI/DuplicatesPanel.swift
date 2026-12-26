import SwiftUI

struct DuplicatesPanel:View{
    @ObservedObject var m:Library
    @State private var matches=[DuplicateSet]()
    @State private var ready=false
    @State private var pending:Pair?
    struct Pair:Identifiable{let id=UUID();let keep:Row,other:Row}
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack{
                Label("重复登录",systemImage:"square.on.square").font(.title2.bold())
                Spacer()
                Button("完成"){m.duplicatesOpen=false}.keyboardShortcut(.cancelAction)
            }
            Text("按相同 HTTPS 站点、端口和用户名查找。只合并标签和收藏，保留所选记录的标题与分组。").foregroundStyle(.secondary)
            if !ready{ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)}
            else if matches.isEmpty{ContentUnavailableView("没有发现重复登录",systemImage:"checkmark.circle")}
            else{
                ScrollView{
                    LazyVStack(alignment:.leading,spacing:16){
                        ForEach(matches){group in
                            VStack(alignment:.leading,spacing:9){
                                Text(group.id.site+"  ·  "+group.id.account).font(.headline)
                                ForEach(group.rows){row in
                                    HStack{
                                        VStack(alignment:.leading,spacing:4){
                                            Text(row.label).fontWeight(.medium)
                                            Text([m.groupNames[row.group] ?? "",row.url].joined(separator:"  ·  ")).font(.callout).foregroundStyle(.secondary)
                                            Text("ID "+String(row.id.prefix(8))+"  ·  "+row.changed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("定位"){m.duplicatesOpen=false;m.visit(row.id)}
                                        if let other=group.rows.first(where:{$0.id != row.id}){
                                            Button("保留此条…"){pending=Pair(keep:row,other:other)}
                                                .disabled(m.duplicateIssue(row,other) != nil || !m.canMerge || m.stale)
                                        }
                                    }
                                }
                                if let a=group.rows.first,let b=group.rows.dropFirst().first,let issue=m.duplicateIssue(a,b){
                                    Text(issue).font(.callout).foregroundStyle(.orange)
                                }
                            }.padding(14).background(subtle,in:RoundedRectangle(cornerRadius:12))
                        }
                    }
                }
            }
        }.padding(22).frame(width:675,height:510)
        .task(id:ObjectIdentifier(m.listCache)){
            ready=false
            let version=m.listCache,rows=m.rows
            let items=await Task.detached(priority:.utility){DuplicateSet.find(rows)}.value
            if !Task.isCancelled && m.opened && version===m.listCache{matches=items;ready=true}
        }
        .confirmationDialog("确认合并这两条登录？",isPresented:Binding(get:{pending != nil},set:{if !$0{pending=nil}}),titleVisibility:.visible,presenting:pending){pair in
            Button("合并并移入回收站"){m.duplicatesOpen=false;m.combine(pair.keep,pair.other)}
        }message:{pair in
            let tags=Array(Set(pair.keep.tags+pair.other.tags)).filter{$0 != "Favorite"}.sorted()
            Text("保留「\(pair.keep.label)」 · \(pair.keep.id.prefix(8))\n移入回收站「\(pair.other.label)」 · \(pair.other.id.prefix(8))\n标签  \(tags.joined(separator:"、"))\n收藏  \(pair.keep.star || pair.other.star ? "是":"否")\n另一条的附件、自定义字段和历史随原件留在回收站。")
        }
    }
}

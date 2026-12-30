import SwiftUI

struct MergeSheet:View{
    @ObservedObject var m:Library
    let input:MergeInput
    @State private var choices=[String:String]()
    private var replica:Bool{input.replicaSnapshot != nil}
    var body:some View{
        let plan=input.plan
        VStack(alignment:.leading,spacing:14){
            Text(input.automatic ? "请选择有冲突的条目版本":"合并密码库").font(.title.bold())
            Text((replica ? "iCloud Drive · ":"主库 · ")+input.file.path).lineLimit(2).truncationMode(.middle)
            Text(replica ? "这台 Mac · 尚未同步的本机修改":"副本 · "+(input.version==nil ? input.source.path:input.title)).lineLimit(2).truncationMode(.middle)
            HStack{
                Text("新增 \(plan.added) 项");Spacer();Text("更新 \(plan.updated) 项");Spacer()
                Text("新增 \(plan.folders) 组");Spacer();Text("需选择 \(plan.conflicts.count) 项")
            }.padding().background(Color.accentColor.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
            if !plan.conflicts.isEmpty{
                Text("还有 "+String(plan.conflicts.count-choices.count)+" 项需要选择。时间使用 UTC，无法仅凭时间判断先后。").font(.callout)
                ScrollView{
                    LazyVStack(alignment:.leading,spacing:10){
                        ForEach(plan.conflicts){item in
                            VStack(alignment:.leading,spacing:6){
                                Text(item.title+" · "+String(item.id.prefix(8))).font(.headline).lineLimit(2)
                                Text("差异 · "+item.reason).foregroundStyle(.secondary)
                                Picker("",selection:Binding(get:{choices[item.id] ?? ""},set:{choices[item.id]=$0.isEmpty ? nil:$0})){
                                    Text("暂未选择").tag("")
                                    Text((replica ? "iCloud · ":"主库 · ")+item.left).tag("local")
                                    Text((replica ? "这台 Mac · ":"副本 · ")+item.right).tag("remote")
                                }.pickerStyle(.radioGroup).labelsHidden()
                            }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(subtle,in:RoundedRectangle(cornerRadius:12))
                        }
                    }
                }.frame(height:280)
            }
            Text(replica ? "将先在本机备份两个加密版本，再把选定结果写入 iCloud Drive 和本机副本。":"仅写入主库。将先在本机备份两份原件。已有分组沿用主库设置，新增条目可能包含浏览器网址和工具授权，请仅合并可信副本。").font(.callout).foregroundStyle(.secondary)
            HStack{
                Button(input.automatic ? "稍后处理":"取消"){m.cancelMerge()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("备份并合并"){m.applyMerge(input,choices:choices)}.buttonStyle(.borderedProminent).disabled(choices.count != plan.conflicts.count)
            }
        }.padding(24).frame(width:630).interactiveDismissDisabled()
    }
}

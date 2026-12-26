import SwiftUI

struct BatchPanel:View {
    @ObservedObject var m:Library
    let ids:Set<String>
    @State private var choice=BatchChoice.group
    @State private var target=""
    @State private var tag=""
    var body:some View{
        VStack(alignment:.leading,spacing:18){
            Text("批量整理 · \(ids.count) 项").font(.title2.bold())
            Picker("操作",selection:$choice){
                ForEach(BatchChoice.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented).labelsHidden()
            if choice == .group{
                Picker("目标分组",selection:$target){
                    Text("请选择").tag("")
                    ForEach(m.groups){Text($0.name).tag($0.id)}
                }
            }else if choice == .tag{TextField("添加一个标签，保留原有标签",text:$tag)}
            Text("修改将一起保存到当前密码库。未勾选的条目保持不变。").foregroundStyle(.secondary)
            HStack{
                Spacer()
                Button("取消"){m.batchOpen=false}.keyboardShortcut(.cancelAction)
                Button("应用到 \(ids.count) 项"){
                    m.batchOpen=false
                    m.batchUpdate(choice,ids:ids,value:choice == .group ? target:tag)
                }.buttonStyle(.borderedProminent)
                    .disabled(ids != m.marked || ids.isEmpty || m.stale || (choice == .group && target.isEmpty) || (choice == .tag && tag.isEmpty))
            }
        }.padding(24).frame(width:475)
    }
}

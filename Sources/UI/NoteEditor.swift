import SwiftUI

struct NoteEditor:View {
    @ObservedObject var m:Library
    @Binding var row:Row
    @State private var preview=false
    @State private var tags=""
    @State private var ready=false
    @State private var changed=0
    @State private var dirty=false
    @State private var discard=false
    init(m:Library,row:Binding<Row>){
        self.m=m;_row=row
        _tags=State(initialValue:row.wrappedValue.tags.filter{$0 != "Favorite"}.joined(separator:", "))
    }
    func stage(){
        guard ready,m.opened,m.draft != nil else{return}
        var r=row
        r.tags=tags.components(separatedBy:CharacterSet(charactersIn:",，;；")).map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}.filter{!$0.isEmpty && $0 != "Favorite"}
        m.stageDraft(EditorSnapshot(r));m.pendingNote=r;dirty=true;changed+=1
    }
    func commit(_ close:Bool){
        if m.pendingNote==nil && row.id.isEmpty {stage()}
        guard m.flushNote() else{m.problem="尚未保存，请稍后重试。";return}
        if row.id.isEmpty {row.id=m.chosen}
        dirty=false
        if close {m.draft=nil}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            TextField("笔记标题",text:$row.title).textFieldStyle(.plain).font(.title2.bold())
            HStack{
                Picker("分组",selection:$row.group){ForEach(m.groups){Text($0.name).tag($0.id)}}.frame(maxWidth:280)
                TextField("标签，用逗号分隔",text:$tags)
            }
            HStack{
                Toggle("置顶",isOn:Binding(get:{row.pinned==true},set:{row.pinned=$0}))
                Toggle("查看时验证 Touch ID",isOn:Binding(get:{row.guarded==true},set:{row.guarded=$0}))
                Spacer()
                Picker("",selection:$preview){Text("Markdown").tag(false);Text("预览").tag(true)}.pickerStyle(.segmented).frame(width:180)
            }
            Text("额外验证仅限本机 Cove 界面，其他 KDBX 客户端解锁后可读取。").font(.caption).foregroundStyle(.secondary)
            if preview {ScrollView{MarkdownBody(text:row.notes)}.frame(maxWidth:.infinity,maxHeight:.infinity)}
            else {
                TextEditor(text:$row.notes).font(.system(size:15,design:.monospaced)).padding(10)
                    .background(card,in:RoundedRectangle(cornerRadius:10)).disableAutocorrection(true)
            }
            if !m.problem.isEmpty {Text(m.problem).foregroundStyle(.orange)}
            if m.stale && dirty {Text("主库已变化。完成时将另存加密恢复副本，主库保持不变。").foregroundStyle(.orange)}
            HStack{
                Text(String(row.notes.count)+" 字 · "+(m.stale ? "保存已暂停":dirty ? "等待自动保存":m.savingChanges ? "正在加密保存":row.id.isEmpty ? "输入后自动保存":"已写入本机")).foregroundStyle(.secondary)
                Spacer()
                if row.id.isEmpty && !dirty {Button("取消"){m.draft=nil}}
                if dirty && (m.stale || !m.problem.isEmpty){
                    Button("放弃未保存内容"){discard=true}.confirmationDialog("放弃本次未保存的修改？",isPresented:$discard){
                        Button("放弃并退出",role:.destructive){m.finishDraft();m.pendingNote=nil;m.draft=nil}
                    }
                }
                Button(m.stale && dirty ? "另存恢复副本":"完成"){commit(true)}.keyboardShortcut("s").buttonStyle(.borderedProminent)
            }
        }.onAppear{ready=true;if m.resuming != nil{stage()}}
        .onChange(of:tags){_,_ in stage()}
        .onChange(of:row){old,new in if old.id==new.id{stage()}}
        .task(id:changed){
            guard dirty else{return}
            do{try await Task.sleep(for:.seconds(1.3))}catch{return}
            if !Task.isCancelled && m.opened && !m.stale && m.draft != nil {commit(false)}
        }
    }
}

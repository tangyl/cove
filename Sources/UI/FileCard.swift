import SwiftUI

extension Library {
    func dropFiles(_ urls:[URL],into row:Row?,prefix:String="")->Bool {
        guard !urls.isEmpty,urls.allSatisfy({$0.isFileURL}),packageReady else{return false}
        let token=session
        DispatchQueue.main.async{if token==self.session{self.importURLs(urls,into:row,prefix:prefix)}}
        return true
    }
}
extension Row{
    var packageSummary:String{
        let files=attachments ?? []
        return "\(files.count) 个文件 · "+ByteCountFormatter.string(fromByteCount:Int64(files.reduce(0){$0+$1.size}),countStyle:.file)
    }
}
struct PackageDrop:View {
    @ObservedObject var m:Library
    let row:Row?
    var prefix=""
    @State private var hovered=false
    var body:some View{
        Button{m.importFiles(into:row,prefix:prefix)}label:{
            Label(row==nil ? "拖入文件或目录新建包":"拖入或点按追加文件和目录",systemImage:"folder.badge.plus")
                .font(.callout).frame(maxWidth:.infinity).padding(.vertical,12)
                .foregroundStyle(blue).background(blue.opacity(hovered ? 0.16:0.04),in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(blue.opacity(0.45),style:StrokeStyle(lineWidth:1,dash:[5,4])))
        }.buttonStyle(.plain).dropDestination(for:URL.self){urls,_ in m.dropFiles(urls,into:row,prefix:prefix)}isTargeted:{hovered=$0}
    }
}
// Keep the directory index local to the visible detail, including for
// Touch ID protected packages. Search edits reuse the existing sort order.
private final class DirectoryViewCache{
    private var last:PackageIndex?
    private var files:[FileInfo]?
    private var directories:[String]?
    func index(_ row:Row)->PackageIndex{
        if let last,files==row.attachments,directories==row.directories{return last}
        let fresh=PackageIndex(row)
        files=row.attachments
        directories=row.directories
        last=fresh
        return fresh
    }
}
struct FileCard:View {
    @State private var directoryCache=DirectoryViewCache()
    @ObservedObject var m:Library
    let row:Row
    @AppStorage("flatPackageList") private var flat=false
    @State private var search=""
    @State private var current=""
    private func editPath(_ op:String,_ path:String=""){
        guard m.packageReady,m.selected==row else{return}
        let session=m.session
        let alert=NSAlert(),field=NSTextField(frame:NSRect(x:0,y:0,width:390,height:26))
        let removing=op=="removeFolder"
        alert.messageText=removing ? "移除空目录？":op=="makeFolder" ? "新建目录":"重命名或移动"
        alert.informativeText=removing ? Caller.safe(path):"输入相对文件包根目录的完整路径。使用 / 分隔目录，不会覆盖已有文件。"
        if !removing{
            field.stringValue=path.isEmpty ? PackageIndex.join(current,"未命名目录"):path
            alert.accessoryView=field;alert.window.initialFirstResponder=field
        }
        alert.addButton(withTitle:"取消");alert.addButton(withTitle:removing ? "移除":"保存")
        m.edgeDialog=alert;m.edgeActive=true
        let result=alert.runModal()
        guard m.session==session else{return}
        m.edgeDialog=nil;m.edgeActive=false
        guard result == .alertSecondButtonReturn,m.packageReady,m.selected==row else{return}
        let target=field.stringValue
        if !removing && !PackageCopy.safe(target){m.problem=PackageError.path.rawValue;return}
        if op=="moveMember" && target==path{return}
        let action=removing ? "移除空目录":op=="makeFolder" ? "新建目录":"重命名或移动"
        Task{
            guard session==m.session else{return}
            await m.loadApprovals()
            guard session==m.session,m.packageReady,m.selected==row else{return}
            m.perform(op,name:removing ? nil:target,ids:[row.id,path]){ok in
                m.audit(.files,ok ? .done:.failed,action,rowID:row.id,token:session)
            }
        }
    }
    private func folderRow(_ path:String,_ index:PackageIndex)->some View{
        HStack{
            Button{
                flat=false;current=path;search=""
            }label:{
                HStack(spacing:10){
                    Image(systemName:"folder.fill").font(.title2).foregroundStyle(blue)
                    Text(flat || !search.isEmpty ? path:PackageIndex.leaf(path)).lineLimit(2)
                    Spacer()
                    Text("\(index.children[path]?.count ?? 0) 项").foregroundStyle(.secondary).font(.caption)
                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu{
                Button("重命名或移动…"){editPath("moveMember",path)}
                Button("导出目录…"){m.exportAttachment(nil,from:row,subfolder:path)}
                Button("复制目录地址"){m.copy("cove://@"+row.id+"/"+path)}
                if (index.children[path] ?? []).isEmpty{
                    Divider()
                    Button("移除空目录",role:.destructive){editPath("removeFolder",path)}
                }
            }label:{Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).fixedSize()
        }.padding(.vertical,3)
    }
    var body:some View{
        let index=directoryCache.index(row)
        let showPaths=flat || !search.isEmpty
        let names=showPaths ? index.orderedNames.filter{search.isEmpty || $0.localizedCaseInsensitiveContains(search)}:(index.children[current] ?? [])
        let items=names.compactMap{index.paths[$0]}
        VStack(alignment:.leading,spacing:12){
            HStack{
                PackageDrag(m:m,row:row,item:nil).frame(width:28,height:28)
                Text(row.packageSummary).font(.headline)
                Spacer()
                Button("导出整包…"){m.exportAttachment(nil,from:row)}
            }
            if let account=row.accountID {
                if let target=m.activeRow(account){
                    Button("关联账号 · "+target.label){m.filter("all");m.chosen=account}.buttonStyle(.link)
                }else{Text("关联账号已移除").foregroundStyle(.secondary)}
            }
            HStack{
                Text("cove://"+row.title).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("复制唯一地址"){m.copy("cove://@"+row.id)}.buttonStyle(.link)
            }
            HStack{
                if !flat{
                    Button{current=PackageIndex.parent(current);search=""}label:{Image(systemName:"chevron.left")}
                        .disabled(current.isEmpty).help("上级目录")
                    Button("根目录"){current="";search=""}.buttonStyle(.link)
                    if !current.isEmpty{Text("/ "+current).truncationMode(.head).lineLimit(1)}
                }else{Text("全部路径").foregroundStyle(.secondary)}
                Spacer()
                Button{editPath("makeFolder")}label:{Image(systemName:"folder.badge.plus")}.help("新建目录")
                Button{flat.toggle();current="";search=""}label:{Image(systemName:flat ? "folder":"list.bullet")}.help(flat ? "按目录浏览":"显示全部路径")
            }
            PackageDrop(m:m,row:row,prefix:current)
            HStack(spacing:8){
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索整个包的文件和目录",text:$search).textFieldStyle(.plain).onExitCommand{search=""}
                if !search.isEmpty{
                    Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain)
                        .foregroundStyle(.secondary).help("清除搜索").accessibilityLabel("清除文件包搜索")
                }
            }.padding(.horizontal,10).frame(height:32).background(subtle,in:RoundedRectangle(cornerRadius:8))
            if names.isEmpty{Text(search.isEmpty ? "空目录":"没有匹配的路径").foregroundStyle(.secondary)}
            ForEach(names.filter{index.dirs.contains($0)},id:\.self){path in
                Divider()
                folderRow(path,index)
            }
            ForEach(items,id:\.id){file in
                Divider()
                HStack{
                    PackageDrag(m:m,row:row,item:file).frame(width:26,height:26)
                    VStack(alignment:.leading,spacing:4){
                        Text(showPaths ? file.name:PackageIndex.leaf(file.name)).font(.body.weight(.medium)).lineLimit(3).textSelection(.enabled)
                        Text(ByteCountFormatter.string(fromByteCount:Int64(file.size),countStyle:.file)+" · "+String(file.digest.prefix(12)))
                            .foregroundStyle(.secondary).font(.caption.monospaced()).help("SHA-256  "+file.digest)
                    }
                    Spacer()
                    Button("导出"){m.exportAttachment(file,from:row)}
                    Menu{
                        Button("重命名或移动…"){editPath("moveMember",file.name)}
                        Button("替换文件…"){m.importFiles(into:row,replacing:file)}
                        Button("复制 SHA-256"){m.copy(file.digest)}
                        Button("复制文件地址"){m.copy("cove://@"+row.id+"/"+file.name)}
                        Divider()
                        Button("从包中移除",role:.destructive){m.removeMember(file,from:row)}
                    }label:{Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).fixedSize()
                }
            }
            Text("拖动图标到 Finder 可导出明文副本。请核对目标位置并使用 Touch ID。").font(.caption).foregroundStyle(.secondary)
        }.disabled(!m.packageReady).padding(.vertical,16)
        .onChange(of:flat){_,value in if value{current=""}}
        .onChange(of:index.dirs){_,dirs in if !dirs.contains(current){current=""}}
    }
}
struct PackageDrag:NSViewRepresentable {
    let m:Library,row:Row,item:FileInfo?
    func makeNSView(context:Context)->Grip{Grip()}
    func updateNSView(_ v:Grip,context:Context){
        let token=m.session
        v.icon=NSImage(systemSymbolName:item==nil ? "folder.fill":"doc.fill",accessibilityDescription:"拖到 Finder 导出")
        v.toolTip="拖到 Finder 导出"
        v.promise={ [weak m] in
            guard let m,m.packageReady,m.session==token,m.selected==row else{return nil}
            let delegate=Writer(name:row.exportName(item)){[weak m] url in
                guard let m,m.session==token,m.selected==row else{throw PackageError.denied}
                try await m.writePackage(row,member:item,to:url,peer:nil)
            }
            let promise=NSFilePromiseProvider(fileType:item==nil ? "public.folder":"public.data",delegate:delegate)
            promise.userInfo=delegate
            return promise
        }
    }
    final class Writer:NSObject,NSFilePromiseProviderDelegate{
        let name:String,write:@MainActor (URL)async throws->Void
        init(name:String,write:@escaping @MainActor (URL)async throws->Void){self.name=name;self.write=write}
        func filePromiseProvider(_ provider:NSFilePromiseProvider,fileNameForType type:String)->String{name}
        func filePromiseProvider(_ provider:NSFilePromiseProvider,writePromiseTo url:URL,completionHandler:@escaping(Error?)->Void){
            Task{@MainActor in
                do{try await write(url);completionHandler(nil)}catch{completionHandler(error)}
            }
        }
    }
    final class Grip:NSView,NSDraggingSource{
        var icon:NSImage?{didSet{needsDisplay=true}}
        var promise:(()->NSFilePromiseProvider?)?
        override func draw(_ dirtyRect:NSRect){icon?.draw(in:bounds.insetBy(dx:3,dy:3))}
        override func mouseDown(with event:NSEvent){}
        override func mouseDragged(with event:NSEvent){
            guard let provider=promise?(),let icon else{return}
            let drag=NSDraggingItem(pasteboardWriter:provider)
            drag.setDraggingFrame(bounds,contents:icon)
            beginDraggingSession(with:[drag],event:event,source:self)
        }
        func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation{
            context == .outsideApplication ? .copy:[]
        }
    }
}

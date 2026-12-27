import SwiftUI

/// Keep Edge in front. A browser request can own keyboard focus in this
/// panel without activating Cove or raising any of its normal windows.
@MainActor final class FillPanel:NSPanel,NSWindowDelegate {
    private var pending:CheckedContinuation<String?,Never>?
    private var monitor:Task<Void,Never>?
    private weak var input:NSView?
    #if TESTING
    func testPick(_ id:String?){finish(id)}
    #endif
    override var canBecomeKey:Bool{true}
    override var canBecomeMain:Bool{false}

    init(){
        super.init(contentRect:.zero,styleMask:[.nonactivatingPanel,.titled,.fullSizeContentView],backing:.buffered,defer:false)
        title="Cove · Microsoft Edge"
        titleVisibility = .hidden
        titlebarAppearsTransparent=true
        isReleasedWhenClosed=false
        sharingType = .none
        hidesOnDeactivate=false
        level = .floating
        collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        delegate=self
        #if TESTING
        alphaValue=0
        #endif
    }
    override func cancelOperation(_ sender:Any?){finish(nil)}
    func windowWillClose(_ notification:Notification){finish(nil)}
    func windowDidResignKey(_ notification:Notification){finish(nil)}

    private func finish(_ choice:String?){
        guard let done=pending else{return}
        pending=nil
        let accepted=isVisible && isKeyWindow && isOnActiveSpace
        monitor?.cancel();monitor=nil
        delegate=nil
        orderOut(nil)
        contentView=nil
        done.resume(returning:accepted ? choice:nil)
    }

    private func show(_ view:NSView,connection:FileHandle)async->String?{
        guard !Task.isCancelled,LocalLink.waiting(connection),pending==nil,NSApp.modalWindow==nil else{return nil}
        contentView=view
        center()
        return await withTaskCancellationHandler{
            await withCheckedContinuation{resume in
                pending=resume
                let deadline=ProcessInfo.processInfo.systemUptime+90
                monitor=Task{[weak self] in
                    while !Task.isCancelled{
                        try? await Task.sleep(nanoseconds:300_000_000)
                        guard !Task.isCancelled,let self,self.pending != nil else{return}
                        if !LocalLink.waiting(connection) || !self.isOnActiveSpace || ProcessInfo.processInfo.systemUptime>=deadline{
                            self.finish(nil)
                            return
                        }
                    }
                }
                makeKeyAndOrderFront(nil)
                if let input{makeFirstResponder(input)}
            }
        }onCancel:{[weak self] in Task{@MainActor in self?.finish(nil)}}
    }

    func pick(origin:String,vault:String,options:[FillOption],connection:FileHandle)async->String?{
        guard !options.isEmpty else{return nil}
        let picker=FillPicker(origin:origin,vault:vault,options:options){[weak self] id in self?.finish(id)}
        let host=NSHostingView(rootView:picker.ignoresSafeArea().fixedSize())
        host.sizingOptions=[.preferredContentSize,.minSize,.maxSize]
        setContentSize(host.fittingSize)
        return await show(host,connection:connection)
    }

    @objc private func accept(){finish("confirmed")}
    @objc private func decline(){finish(nil)}
    func ask(_ title:String,origin:String,vault:String,info:String,extra:NSView?,action:String,connection:FileHandle)async->Bool{
        let stack=NSStackView()
        stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=14
        stack.edgeInsets=NSEdgeInsets(top:25,left:22,bottom:20,right:22)
        let icon=NSImageView(image:NSApp.applicationIconImage)
        icon.setFrameSize(NSSize(width:34,height:34))
        icon.widthAnchor.constraint(equalToConstant:34).isActive=true
        icon.heightAnchor.constraint(equalToConstant:34).isActive=true
        let heading=NSTextField(labelWithString:title)
        heading.font = .systemFont(ofSize:17,weight:.semibold)
        stack.addArrangedSubview(NSStackView(views:[icon,heading]))
        let width:CGFloat=380
        for (text,bold) in [(origin,true),(vault+"\n"+info,false)]{
            let label=NSTextField(wrappingLabelWithString:text)
            label.font = .systemFont(ofSize:13,weight:bold ? .semibold:.regular)
            label.textColor=bold ? .labelColor:.secondaryLabelColor
            label.lineBreakMode = .byCharWrapping
            label.preferredMaxLayoutWidth=width
            label.widthAnchor.constraint(equalToConstant:width).isActive=true
            stack.addArrangedSubview(label)
        }
        if let extra {
            let size=extra.frame.size
            extra.widthAnchor.constraint(equalToConstant:size.width).isActive=true
            extra.heightAnchor.constraint(equalToConstant:size.height).isActive=true
            stack.addArrangedSubview(extra)
            input=extra is NSTextField ? extra:extra.subviews.first{$0 is NSTextField}
        }
        let cancel=NSButton(title:"取消",target:self,action:#selector(decline))
        cancel.keyEquivalent="\u{1b}"
        let ok=NSButton(title:action,target:self,action:#selector(accept))
        ok.bezelColor = .controlAccentColor
        if extra is NSSecureTextField{ok.keyEquivalent="\r"}
        let buttons=NSStackView(views:[NSView(),cancel,ok])
        buttons.widthAnchor.constraint(equalToConstant:width).isActive=true
        stack.addArrangedSubview(buttons)
        let size=stack.fittingSize
        guard size.height<=(NSScreen.main?.visibleFrame.height ?? 600)-30 else{return false}
        setContentSize(size)
        return await show(stack,connection:connection)=="confirmed"
    }
}

extension Library {
    func pickLogin(_ origin:String,_ file:URL,_ options:[FillOption],connection:FileHandle)async->String?{
        guard fillPanel==nil else{return nil}
        let panel=FillPanel()
        fillPanel=panel
        defer{if fillPanel===panel{fillPanel=nil}}
        return await panel.pick(origin:origin,vault:Caller.safe(file.lastPathComponent),options:options,connection:connection)
    }
    func browserPrompt(_ title:String,origin:String,vault:String,info:String,view:NSView?,action:String,connection:FileHandle)async->Bool{
        guard fillPanel==nil else{return false}
        let panel=FillPanel()
        fillPanel=panel
        defer{if fillPanel===panel{fillPanel=nil}}
        return await panel.ask(title,origin:origin,vault:vault,info:info,extra:view,action:action,connection:connection)
    }
}

import SwiftUI

// Measure state changes plus SwiftUI layout and a bitmap draw,
// including the same short event loop iteration for each step. No disk vault.
@main struct WindowTest {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        let m=Library()
        m.file=URL(fileURLWithPath:"/tmp/CoveWindowTest.kdbx")
        m.opened=true
        m.groups=[Folder(id:"g",name:"Team")]
        m.rows=(0..<2000).map { i in
            Row(id:String(i),group:"g",title:"Portal \(i)",user:"person\(i%100)",url:"https://login\(i).team\(i%100).example",tags:["demo\(i%12)"],star:i%5==0)
        }
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1190,height:765),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        let v=NSHostingView(rootView:Root(m:m).frame(width:1190,height:765).tint(blue).environment(\.locale,Locale(identifier:"zh-Hans")))
        window.contentView=v
        window.setContentSize(NSSize(width:1190,height:765))
        window.displayIfNeeded()
        RunLoop.current.run(until:Date().addingTimeInterval(0.3))
        let image=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
        var beforeBitmap=0.0
        func render(){
            RunLoop.current.run(until:Date().addingTimeInterval(0.001))
            v.layoutSubtreeIfNeeded()
            beforeBitmap=ProcessInfo.processInfo.systemUptime
            v.cacheDisplay(in:v.bounds,to:image)
        }
        func measure(_ name:String, _ repetitions:Int, _ run:(Int)->Void) {
            var elapsed=[Double](),layout=[Double]()
            for i in 0..<repetitions{
                let start=ProcessInfo.processInfo.systemUptime
                autoreleasepool{run(i);render()}
                layout.append((beforeBitmap-start)*1000)
                elapsed.append((ProcessInfo.processInfo.systemUptime-start)*1000)
            }
            let mean=elapsed.reduce(0,+)/Double(elapsed.count)
            print(name,String(format:"%.2f ms/action including bitmap, %.2f ms before bitmap",mean,layout.reduce(0,+)/Double(layout.count)),elapsed.map{Int($0)})
        }
        render()
        m.query="person1"
        render()
        let terms=["p","pe","per","pers","perso","person","person1","person12"]
        measure("type + window",8){i in m.query=terms[i]}
        precondition(m.visible.count==20)
        // Compare the 4.4 synchronous path above with actual text-field input.
        measure("text field + window",terms.count){i in
            m.typeQuery(terms[i])
            precondition(!m.lookingUp)
            precondition(m.query==terms[i])
        }
        precondition(m.visible.count==20 && m.selected?.user=="person12")
        m.filter("domain")
        render()
        m.move(1)
        render()
        measure("next in domain + window",8){_ in m.move(1)}
        precondition(m.selected?.id=="900")
        m.filter("account")
        render()
        m.move(1)
        render()
        measure("next in account + window",8){_ in m.move(1)}
        precondition(m.selected?.id=="900")
        // Exercise the background path with an actual mounted list as well.
        m.filter("all")
        m.rows += (2000..<4000).map { i in
            Row(id:String(i),group:"g",title:"Portal "+String(i),user:"person"+String(i%100))
        }
        m.typeQuery("person12")
        precondition(m.lookingUp)
        m.typeQuery("person13")
        let deadline=Date().addingTimeInterval(5)
        while m.lookingUp && Date()<deadline{
            RunLoop.current.run(until:Date().addingTimeInterval(0.001))
        }
        render()
        precondition(!m.lookingUp && m.visible.count==40 && m.selected?.user=="person13")
        print("PASS offscreen window actions, small and large searches")
        QuickAccess.shared.install(m){}
        QuickAccess.shared.toggle()
        RunLoop.current.run(until:Date().addingTimeInterval(0.25))
        precondition(m.quickWindow?.isVisible==true)
        m.lock()
        precondition(m.quickWindow==nil && m.past.isEmpty && !m.opened)
        print("PASS quick panel open, lock dismissal, shortcut registered",m.hotkeyOK)

        // AppKit must dispatch activation and key-window events. A bare
        // RunLoop pump leaves the test app inactive and must not arm Touch ID.
        alarm(18)
        Task{@MainActor in
            await checkReviewWindows()
            alarm(0)
            exit(0)
        }
        app.run()
        preconditionFailure("AppKit stopped before completing approval tests")
    }

    @MainActor static func checkReviewWindows()async{
        let mock=TouchRequest(title:"执行命令",symbol:"terminal.fill",subject:"Demo · 测试",command:"cove demo version",
            fields:[.init("folder","执行目录","/tmp")],notice:"模拟审批，不执行程序。",canRemember:true)
        func makePanel()->ReviewPanel{
            ReviewPanel(contentRect:.zero,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        }
        // Keep a main window open, just like an unlocked instance of Cove.
        // Switching away from the last accessory panel can deactivate the app.
        let main=NSWindow(contentRect:NSRect(x:0,y:0,width:320,height:80),styleMask:[.titled],backing:.buffered,defer:false)
        main.title="Cove · 模拟审批测试"
        main.center()
        NSApp.activate(ignoringOtherApps:true)
        main.makeKeyAndOrderFront(nil)
        defer{main.orderOut(nil)}
        for _ in 0..<100 {
            if NSApp.isActive && main.isKeyWindow{break}
            try? await Task.sleep(nanoseconds:20_000_000)
        }
        precondition(NSApp.isActive && main.isKeyWindow)
        let initial=makePanel()
        var scans=[ApprovalScope]()
        initial.testScan={state,attempt in
            scans.append(attempt.scope)
            state.complete(attempt,verified:true)
        }
        let one=await initial.present(mock,seconds:3)
        precondition(one == .once && scans==[.once] && !initial.isVisible && initial.review==nil)
        print("PASS embedded Touch ID view attached before first scan, one touch grants only once")
        let lasting=makePanel()
        lasting.testScan={state,attempt in
            scans.append(attempt.scope)
            if attempt.scope == .once{
                state.select(.permanent)
                state.complete(attempt,verified:true)
                precondition(!state.ended && state.scan==nil)
                state.confirm(.permanent)
            }else{state.complete(attempt,verified:true)}
        }
        let result=await lasting.present(mock,seconds:3)
        precondition(result == .permanent && scans==[.once,.once,.permanent])
        print("PASS explicit scope change requires a distinct scan, stale success ignored")
        let blurred=makePanel()
        var stale:ReviewState.Scan?
        blurred.testScan={state,attempt in
            if let stale{
                precondition(attempt.context !== stale.context && blurred.isKeyWindow)
                state.complete(attempt,verified:true)
                return
            }
            stale=attempt
            main.makeKeyAndOrderFront(nil)
            precondition(main.isKeyWindow && state.paused && !state.ended && state.scan==nil)
            state.complete(attempt,verified:true)
            precondition(!state.ended)
            Task{@MainActor in
                try? await Task.sleep(nanoseconds:100_000_000)
                blurred.reveal()
                try? await Task.sleep(nanoseconds:100_000_000)
                precondition(blurred.isKeyWindow && state.scan==nil && state.paused)
                state.resume()
            }
        }
        let resumed=await blurred.present(mock,seconds:4)
        precondition(stale != nil && resumed == .once && !blurred.isVisible)
        print("PASS switching windows keeps the request, reveal and resume require a fresh scan")
        let away=makePanel()
        var lost=false
        away.testScan={state,attempt in
            NotificationCenter.default.post(name:NSApplication.willResignActiveNotification,object:NSApp)
            lost=state.paused
            state.complete(attempt,verified:true)
            precondition(!state.ended)
            away.cancelOperation(nil)
        }
        let awayResult=await away.present(mock,seconds:3)
        precondition(lost && awayResult==nil && !away.isVisible)
        print("PASS deactivation retires the scan, Escape cancels the paused request")
        let timed=makePanel()
        timed.testScan={state,_ in state.pause()}
        let start=ProcessInfo.processInfo.systemUptime
        let choice=await timed.present(mock,seconds:0.24)
        let elapsed=ProcessInfo.processInfo.systemUptime-start
        precondition(choice==nil && !timed.isVisible && NSApp.modalWindow==nil && elapsed>=0.20 && elapsed<3)
        let lib=Library()
        lib.opened=true;lib.edgeActive=true
        let locked=makePanel()
        lib.reviewPanel=locked
        locked.testScan={state,attempt in
            state.pause()
            lib.lock()
            state.complete(attempt,verified:true)
        }
        let afterLock=await locked.present(mock,seconds:3)
        precondition(afterLock==nil && !lib.opened && lib.reviewPanel==nil && !locked.isVisible)
        print("PASS timeout, lock cancellation and late callback cannot approve")
    }
}

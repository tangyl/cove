import AppKit
import IOKit

/// A closed lid alone is not sufficient. Require a non-built-in display
/// that is online, awake and actively drawing. Never infer closure from LA.
enum MacLid:Equatable {
    case unknown,open,closed,external
    var down:Bool{self == .closed || self == .external}
    static func classify(down:Bool?,external:Bool)->Self{
        guard let down else{return .unknown}
        return down ? (external ? .external:.closed):.open
    }
    static func read()->Self{
        let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else{return .unknown}
        defer{IOObjectRelease(service)}
        guard let value=IORegistryEntryCreateCFProperty(service,"AppleClamshellState" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue(),
              CFGetTypeID(value)==CFBooleanGetTypeID(),let down=value as? Bool else{return .unknown}
        return classify(down:down,external:down && externalDisplayActive())
    }
    private static func externalDisplayActive()->Bool{
        var ids=[CGDirectDisplayID](repeating:0,count:32),n:UInt32=0
        guard CGGetActiveDisplayList(UInt32(ids.count),&ids,&n) == .success else{return false}
        return ids.prefix(Int(n)).contains{ id in
            id != kCGNullDirectDisplay && CGDisplayIsOnline(id) != 0 &&
            CGDisplayIsBuiltin(id)==0 && CGDisplayIsAsleep(id)==0
        }
    }
}

extension Library {
    private var liveLid:MacLid{
        #if TESTING
        return testLid
        #else
        return MacLid.read()
        #endif
    }
    var noSensor:Bool{
        #if TESTING
        return testNoSensor
        #else
        return sensorless==true
        #endif
    }
    /// Distinguish a Mac that has no reader from a Mac started with
    /// its own reader hidden. A Touch ID error never enables a new method.
    func refreshLid(){
        let next=liveLid
        #if !TESTING
        if sensorless==nil && !next.down{sensorless=PINPolicy.noSensor()}
        #endif
        guard next != lid else{return}
        let before=offersPIN
        lid=next
        guard before != offersPIN else{return}
        authRevision=UUID()
        pendingWindowUnlock=false
        vaultContext?.invalidate()
        reviewPanel?.cancelOperation(nil)
        edgeContext?.invalidate()
        fillPanel?.cancelOperation(nil)
    }
    func observeDisplays(){
        NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main){[weak self] _ in
            MainActor.assumeIsolated{self?.refreshLid()}
        }
        for event in [NSWorkspace.didWakeNotification,NSWorkspace.screensDidWakeNotification]{
            NSWorkspace.shared.notificationCenter.addObserver(forName:event,object:nil,queue:.main){[weak self] _ in
                MainActor.assumeIsolated{self?.refreshLid()}
            }
        }
    }
    /// Check again at the moment of use even if the display-change
    /// notification has not reached the application yet.
    func currentAuth(_ revision:UUID)->Bool{
        guard authRevision==revision else{return false}
        guard offersPIN else{return true}
        if requiresLid{return lid == .external && liveLid == .external}
        #if TESTING
        return testNoSensor
        #else
        return PINPolicy.noSensor()
        #endif
    }
}

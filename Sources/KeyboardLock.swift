import Cocoa
import SwiftUI
import ApplicationServices

final class KeyboardLockState:ObservableObject {
    @Published var remaining=120
}
struct KeyboardLockView:View {
    @ObservedObject var state:KeyboardLockState
    let unlock:()->Void
    var body:some View {
        HStack(spacing:14){
            Image(systemName:"keyboard.badge.ellipsis").font(.title2)
            VStack(alignment:.leading,spacing:3){
                Text("Keyboard locked").font(.headline)
                Text("Unlocks in \(state.remaining)s").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Unlock",action:unlock).buttonStyle(.glass).controlSize(.large)
        }.padding(18)
    }
}
final class KeyboardLock:NSObject,NSWindowDelegate {
    static let duration:TimeInterval=120
    let state=KeyboardLockState()
    private var panel:NSPanel?
    private var tap:CFMachPort?
    private var source:CFRunLoopSource?
    private var timer:Timer?
    private var deadline:Date?
    static func blocks(_ type:CGEventType)->Bool {
        type == .keyDown || type == .keyUp || type == .flagsChanged || type.rawValue == 14
    }
    func start(){
        if tap != nil {panel?.orderFrontRegardless();return}
        guard AXIsProcessTrusted() else {
            let alert=NSAlert();alert.messageText="Allow keyboard locking"
            alert.informativeText="Enable Pocket in System Settings → Privacy & Security → Accessibility, then choose Lock Keyboard again. Mouse and trackpad stay available."
            alert.addButton(withTitle:"Open Settings");alert.addButton(withTitle:"Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                let options=[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            return
        }
        showPanel()
        let mask:CGEventMask=(1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << 14)
        let callback:CGEventTapCallBack={_,type,event,context in
            guard let context=context else{return Unmanaged.passUnretained(event)}
            let owner=Unmanaged<KeyboardLock>.fromOpaque(context).takeUnretainedValue()
            // A disabled tap must fail open, never silently claim to still be locked.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                DispatchQueue.main.async{owner.unlock()}
                return Unmanaged.passUnretained(event)
            }
            return KeyboardLock.blocks(type) ? nil:Unmanaged.passUnretained(event)
        }
        guard let created=CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback:callback,userInfo:Unmanaged.passUnretained(self).toOpaque()) else {
            unlock()
            let alert=NSAlert();alert.messageText="Couldn’t lock keyboard";alert.informativeText="Check Pocket’s Accessibility permission, then try again.";alert.runModal();return
        }
        tap=created
        guard let runSource=CFMachPortCreateRunLoopSource(kCFAllocatorDefault,created,0) else{unlock();return}
        source=runSource;CFRunLoopAddSource(CFRunLoopGetMain(),runSource,.commonModes)
        deadline=Date().addingTimeInterval(Self.duration);state.remaining=Int(Self.duration)
        let tick=Timer(timeInterval:0.25,repeats:true){[weak self] _ in self?.updateCountdown()}
        timer=tick;RunLoop.main.add(tick,forMode:.common)
        NotificationCenter.default.addObserver(self,selector:#selector(unlock),name:NSApplication.willTerminateNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(unlock),name:NSWorkspace.willSleepNotification,object:nil)
    }
    private func showPanel(){
        if panel == nil {
            let window=NSPanel(contentRect:NSRect(x:0,y:0,width:330,height:82),styleMask:[.titled,.closable,.utilityWindow],backing:.buffered,defer:false)
            window.title="Clean Keyboard";window.titlebarAppearsTransparent=true
            window.isReleasedWhenClosed=false;window.hidesOnDeactivate=false;window.level = .floating
            window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
            window.delegate=self
            let host=NSHostingView(rootView:KeyboardLockView(state:state,unlock:{[weak self] in self?.unlock()}));host.sizingOptions=[]
            window.contentView=host;window.setContentSize(NSSize(width:330,height:82));panel=window
        }
        panel?.center();panel?.orderFrontRegardless();NSApp.activate(ignoringOtherApps:true)
    }
    private func updateCountdown(){
        guard let deadline=deadline else{return}
        state.remaining=max(0,Int(ceil(deadline.timeIntervalSinceNow)))
        if state.remaining==0{unlock()}
    }
    @objc func unlock(){
        if let tap=tap{CGEvent.tapEnable(tap:tap,enable:false);CFMachPortInvalidate(tap)}
        if let source=source{CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes)}
        tap=nil;source=nil;timer?.invalidate();timer=nil;deadline=nil
        panel?.orderOut(nil)
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    func windowWillClose(_ notification:Notification){unlock()}
    deinit{unlock()}
}

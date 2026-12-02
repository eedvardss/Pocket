import ApplicationServices
import Cocoa
import SwiftUI

/// Swallows keyboard input for two minutes so the keyboard can be cleaned.
/// Mouse and trackpad keep working. This is a cleaning aid, not a security lock.
@MainActor
final class KeyboardLock: NSObject {
    nonisolated static let duration: TimeInterval = 120
    /// NSEvent.EventType.systemDefined: media and brightness keys.
    nonisolated static let systemDefinedEvent: UInt32 = 14

    let state = KeyboardLockState()
    private var panel: SpotlightPanel?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var deadline: Date?

    nonisolated static func blocks(_ type: CGEventType) -> Bool {
        type == .keyDown || type == .keyUp || type == .flagsChanged || type.rawValue == systemDefinedEvent
    }

    func start() {
        if tap != nil {
            panel?.window?.orderFrontRegardless()
            return
        }
        guard AXIsProcessTrusted() else {
            askForAccessibility()
            return
        }
        showPanel()

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << Self.systemDefinedEvent)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<KeyboardLock>.fromOpaque(context).takeUnretainedValue()
            // A disabled tap must fail open, never silently claim to still be locked.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                DispatchQueue.main.async { owner.unlock() }
                return Unmanaged.passUnretained(event)
            }
            return KeyboardLock.blocks(type) ? nil : Unmanaged.passUnretained(event)
        }
        guard let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            unlock()
            let alert = NSAlert()
            alert.messageText = "Couldn’t lock keyboard"
            alert.informativeText = "Check Pocket’s Accessibility permission, then try again."
            alert.runModal()
            return
        }
        tap = created
        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            unlock()
            return
        }
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)

        deadline = Date().addingTimeInterval(Self.duration)
        state.remaining = Int(Self.duration)
        let tick = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCountdown() }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)

        // Never leave the keyboard locked across sleep or after Pocket quits.
        NotificationCenter.default.addObserver(self, selector: #selector(unlock), name: NSApplication.willTerminateNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(unlock), name: NSWorkspace.willSleepNotification, object: nil)
    }

    private func askForAccessibility() {
        let alert = NSAlert()
        alert.messageText = "Allow keyboard locking"
        alert.informativeText = "Enable Pocket in System Settings → Privacy & Security → Accessibility, then choose Lock Keyboard again. Mouse and trackpad stay available."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func showPanel() {
        if panel == nil {
            let panel = SpotlightPanel(KeyboardLockView(state: state) { [weak self] in self?.unlock() }, closesWhenInactive: false)
            panel.window?.level = .floating
            panel.window?.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.onClose = { [weak self] in self?.unlock() }
            // Stays up whatever else opens: it's the way to unlock.
            panel.isExclusive = false
            self.panel = panel
        }
        panel?.present()
    }

    private func updateCountdown() {
        guard let deadline else { return }
        state.remaining = max(0, Int(ceil(deadline.timeIntervalSinceNow)))
        if state.remaining == 0 { unlock() }
    }

    /// Closing the bar calls back into `unlock`; this keeps that from going round again.
    private var unlocking = false

    @objc func unlock() {
        guard !unlocking else { return }
        unlocking = true
        defer { unlocking = false }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
        timer?.invalidate()
        timer = nil
        deadline = nil
        // Closed, not just hidden, so its key and mouse watchers are removed too.
        if panel?.isOpen == true { panel?.close() } else { panel?.window?.orderOut(nil) }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    isolated deinit {
        unlock()
    }
}

final class KeyboardLockState: ObservableObject {
    @Published var remaining = Int(KeyboardLock.duration)
}

/// One capsule: what's happening, the time left, and a button for the mouse (the keys are locked).
struct KeyboardLockView: View {
    @ObservedObject var state: KeyboardLockState
    let unlock: () -> Void

    var body: some View {
        SpotlightBar(symbol: "keyboard", panelBelow: false) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Keyboard locked").font(.system(size: Spot.barFont))
                Text("\(state.remaining) s")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } trailing: {
            Button(action: unlock) {
                Text("Unlock")
                    .font(.system(size: 16, weight: .medium))
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Capsule().fill(.primary.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .animation(.default, value: state.remaining)
    }
}

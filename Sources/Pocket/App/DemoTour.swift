#if DEBUG
import Cocoa

/// `Pocket --demo-tour` (debug builds only) walks through Mac Check by itself for a screen
/// recording: it opens the menu bar menu, opens Mac Check, shows the details, runs
/// Find Big Stuff, then closes and quits. A plain backdrop hides other windows and the desktop,
/// and folders in the home folder are left out of Find Big Stuff so no personal names show.
/// If POCKET_DEMO_DONE_FILE is set, that file is created when the tour has finished.
@MainActor
enum DemoTour {
    static func runIfRequested(_ app: AppDelegate) {
        guard CommandLine.arguments.contains("--demo-tour") else { return }
        let backdrop = makeBackdrop()
        backdrop.orderFrontRegardless()

        Task { @MainActor in
            // Time for a screen recording to start.
            try? await Task.sleep(for: .seconds(3))
            // Open the real menu; close it after a moment and choose Mac Check, as a click would.
            let close = Timer(timeInterval: 2.2, repeats: false) { _ in
                MainActor.assumeIsolated { app.statusItem.menu?.cancelTracking() }
            }
            RunLoop.main.add(close, forMode: .common)
            app.statusItem.button?.performClick(nil)
            app.macCheck()

            guard let panel = NSApp.windows.compactMap({ $0.windowController as? MacCheckPanel }).first else { return }
            let model = panel.model
            // Keep personal folder names out of the recording.
            model.includeHomeFolders = false
            while model.phase != .done { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(4))
            model.showDetails = true
            try? await Task.sleep(for: .seconds(3))
            model.findBigStuff()
            while model.isMeasuringSpace { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(5))
            panel.window?.performClose(nil)
            try? await Task.sleep(for: .seconds(1.5))
            // Tell the recorder it can stop, and give it time before the backdrop goes.
            if let done = ProcessInfo.processInfo.environment["POCKET_DEMO_DONE_FILE"] {
                FileManager.default.createFile(atPath: done, contents: nil)
                try? await Task.sleep(for: .seconds(4))
            }
            backdrop.orderOut(nil)
            NSApp.terminate(nil)
        }
    }

    private static func makeBackdrop() -> NSWindow {
        let frame = NSScreen.main?.frame ?? .zero
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .normal
        window.isReleasedWhenClosed = false
        let gradient = NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.19, blue: 0.27, alpha: 1),
                                           NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.12, alpha: 1)])
        let view = GradientView(frame: frame)
        view.gradient = gradient
        window.contentView = view
        return window
    }

    private final class GradientView: NSView {
        var gradient: NSGradient?
        override func draw(_ dirtyRect: NSRect) { gradient?.draw(in: bounds, angle: -90) }
    }
}
#endif

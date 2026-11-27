import Cocoa
import PocketCore

/// The menu bar item and its menu. Each feature window is created on first use and reused.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let keyboardLock = KeyboardLock()
    private let lyrics = LyricsController()
    private let clipboardCleaner = ClipboardCleaner()
    private var cleanTextItem: NSMenuItem!
    private static let cleanTextKey = "cleanCopiedText"
    private(set) var statusItem: NSStatusItem!
    private var panels: [String: PocketWindow] = [:]
    let screenshotLibrary = ScreenshotLibrary()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Pocket")
        statusItem.button?.toolTip = "Pocket"
        statusItem.menu = makeMenu()
        if UserDefaults.standard.bool(forKey: Self.cleanTextKey) { setCleanText(true) }
        // Screenshots keeps reading new screenshots in the background once it has been turned on.
        screenshotLibrary.onClipboardNamed = { [weak self] result in self?.flashNamed(result.name) }
        screenshotLibrary.startIfEnabled()

        openWindowsFromArguments()
        #if DEBUG
        DemoTour.runIfRequested(self)
        #endif
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = { (title: String, action: Selector, key: String) in
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            menu.addItem(entry)
        }
        item("Download", #selector(download), "")
        item("Blackout", #selector(blackout), "")
        item("Convert", #selector(convert), "")
        item("Sketch", #selector(sketch), "")
        item("Lyrics", #selector(toggleLyrics), "")
        item("Speed Test", #selector(speedTest), "")
        item("Mac Check", #selector(macCheck), "")
        item("Screenshots", #selector(screenshots), "")
        menu.addItem(.separator())
        item("Lock Keyboard", #selector(lockKeyboard), "")
        cleanTextItem = NSMenuItem(title: "Clean Copied Text", action: #selector(toggleCleanText), keyEquivalent: "")
        cleanTextItem.target = self
        cleanTextItem.toolTip = "Removes fonts, sizes, colours and links from text as soon as you copy it, so it pastes as plain text"
        menu.addItem(cleanTextItem)
        menu.addItem(.separator())
        item("Quit Pocket", #selector(quit), "q")
        return menu
    }

    /// An accessory app has no visible menu bar, but this menu makes the standard
    /// editing shortcuts (⌘C, ⌘V, ⌘Z…) work in Pocket's windows.
    private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Pocket", action: #selector(quit), keyEquivalent: "q").target = self
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        let commands: [(String, String, String)] = [
            ("Undo", "undo:", "z"),
            ("Redo", "redo:", "Z"),
            ("Cut", "cut:", "x"),
            ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"),
            ("Select All", "selectAll:", "a"),
        ]
        for (title, action, key) in commands {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    /// `Pocket --sketch` and friends open a window at launch, which helps testing.
    private func openWindowsFromArguments() {
        let arguments = CommandLine.arguments
        if arguments.contains("--download") { download() }
        if arguments.contains("--blackout") { blackout() }
        if arguments.contains("--convert") { convert() }
        if arguments.contains("--sketch") { sketch() }
        if arguments.contains("--lyrics") { toggleLyrics() }
        if arguments.contains("--speedtest") { speedTest() }
        if arguments.contains("--maccheck") { macCheck() }
        if arguments.contains("--screenshots") { screenshots() }
    }

    private func show(_ key: String, make: () -> PocketWindow) {
        let panel = panels[key] ?? make()
        panels[key] = panel
        panel.present()
    }

    @objc func download() { show("download") { DownloadPanel() } }
    @objc func blackout() { show("blackout") { BlackoutPanel() } }
    @objc func convert() { show("convert") { ConvertPanel() } }
    @objc func sketch() { show("sketch") { SketchPanel() } }
    @objc func toggleLyrics() { lyrics.toggle() }
    @objc func speedTest() { show("speedtest") { SpeedTestPanel() } }
    @objc func macCheck() { show("maccheck") { MacCheckPanel() } }
    @objc func screenshots() { show("screenshots") { ScreenshotsPanel(library: screenshotLibrary) } }

    /// A quiet sign that a clipboard screenshot got its name: the menu bar icon turns into a tick for a moment.
    func flashNamed(_ name: String) {
        guard let button = statusItem.button else { return }
        let normal = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Pocket")
        button.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Named \(name)")
        button.toolTip = "Clipboard screenshot named “\(name).png”"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak button] in
            button?.image = normal
            button?.toolTip = "Pocket"
        }
    }

    /// Opens a file in Blackout, which saves a redacted copy and never changes the original.
    func openInBlackout(_ url: URL) {
        show("blackout") { BlackoutPanel() }
        (panels["blackout"] as? BlackoutPanel)?.model.load({ try RedactionDocument(url: url) }, source: url)
    }

    /// Puts an image on a new Sketch page to draw over.
    func openInSketch(_ url: URL, name: String) {
        show("sketch") { SketchPanel() }
        (panels["sketch"] as? SketchPanel)?.addImagePage(url, name: name)
    }
    @objc func lockKeyboard() { keyboardLock.start() }
    @objc func toggleCleanText() { setCleanText(!clipboardCleaner.isRunning) }

    private func setCleanText(_ enable: Bool) {
        var on = enable
        if on, NSPasteboard.general.accessBehavior == .alwaysDeny {
            explainClipboardAccess()
            on = false
        }
        if on { clipboardCleaner.start() } else { clipboardCleaner.stop() }
        cleanTextItem.state = on ? .on : .off
        UserDefaults.standard.set(on, forKey: Self.cleanTextKey)
    }

    private func explainClipboardAccess() {
        let alert = NSAlert()
        alert.messageText = "Pocket can’t read the clipboard"
        alert.informativeText = "To clean copied text, allow Pocket in System Settings › Privacy & Security › Paste from Other Apps."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}

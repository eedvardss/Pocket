import Cocoa

/// The menu bar item and its menu. Each feature window is created on first use and reused.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let keyboardLock = KeyboardLock()
    private let lyrics = LyricsController()
    private var statusItem: NSStatusItem!
    private var panels: [String: Panel] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Pocket")
        statusItem.button?.toolTip = "Pocket"
        statusItem.menu = makeMenu()

        openWindowsFromArguments()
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
        menu.addItem(.separator())
        item("Lock Keyboard", #selector(lockKeyboard), "")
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
    }

    private func show(_ key: String, make: () -> Panel) {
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
    @objc func lockKeyboard() { keyboardLock.start() }
    @objc func quit() { NSApp.terminate(nil) }
}

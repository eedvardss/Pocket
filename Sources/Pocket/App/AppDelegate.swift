import Cocoa
import PocketCore

/// The menu bar item and its menu. Each feature window is created on first use and reused.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let keyboardLock = KeyboardLock()
    private let lyrics = LyricsController()
    private let clipboardCleaner = ClipboardCleaner()
    private let linkCleaner = ClipboardLinkCleaner()
    private static let cleanLinksKey = "cleanCopiedLinks"
    /// Switches restored at launch don't explain themselves again.
    private static var launching = false
    private var launcher: LauncherPanel!
    private static let cleanTextKey = "cleanCopiedText"
    private(set) var statusItem: NSStatusItem!
    private var panels: [String: PocketWindow] = [:]
    let screenshotLibrary = ScreenshotLibrary()
    let colorHistory = ColorHistory()
    private lazy var colorWatcher = CopiedColorWatcher(history: colorHistory)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Pocket")
        statusItem.button?.toolTip = "Pocket"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleLauncher)
        launcher = makeLauncher()
        if UserDefaults.standard.bool(forKey: Self.cleanTextKey) { setCleanText(true) }
        Self.launching = true
        if UserDefaults.standard.bool(forKey: Self.cleanLinksKey) { setCleanLinks(true) }
        Self.launching = false
        // Screenshots keeps reading new screenshots in the background once it has been turned on.
        screenshotLibrary.onClipboardNamed = { [weak self] result in self?.flashNamed(result.name) }
        screenshotLibrary.startIfEnabled()
        // Keeps colour codes copied anywhere for the Color Picker (only when macOS allows reading copies).
        colorWatcher.start()

        openWindowsFromArguments()
        #if DEBUG
        DemoTour.runIfRequested(self)
        #endif
    }

    private func makeLauncher() -> LauncherPanel {
        let model = LauncherModel()
        let item = { (symbol: String, title: String, action: @escaping () -> Void) in
            LauncherModel.Item(symbol: symbol, title: title, action: action)
        }
        model.tools = [
            item("arrow.down.circle", "Download") { [weak self] in self?.download() },
            item("eye.slash", "Blackout") { [weak self] in self?.blackout() },
            item("arrow.triangle.2.circlepath", "Convert") { [weak self] in self?.convert() },
            item("arrow.down.right.and.arrow.up.left", "Compress") { [weak self] in self?.compress() },
            item("pencil.and.scribble", "Sketch") { [weak self] in self?.sketch() },
            item("music.note", "Lyrics") { [weak self] in self?.toggleLyrics() },
            item("gauge.with.dots.needle.67percent", "Speed Test") { [weak self] in self?.speedTest() },
            item("stethoscope", "Mac Check") { [weak self] in self?.macCheck() },
            item("camera.viewfinder", "Screenshots") { [weak self] in self?.screenshots() },
            item("camera.filters", "Photo Editor") { [weak self] in self?.photoEditor() },
            item("sparkles.rectangle.stack", "Beautify") { [weak self] in self?.beautify() },
            item("doc.richtext", "PDF") { [weak self] in self?.pdf() },
            item("person.and.background.dotted", "Remove Background") { [weak self] in self?.removeBackground() },
            item("eyedropper", "Color Picker") { [weak self] in self?.colorPicker() },
            item("globe", "Time Zones") { [weak self] in self?.timeZones() },
        ]
        model.switches = [
            item("keyboard", "Lock Keyboard") { [weak self] in self?.lockKeyboard() },
            // Removes fonts, sizes, colours and links from text as soon as you copy it.
            LauncherModel.Item(symbol: "textformat", title: "Clean Copied Text", isToggle: true) { [weak self, weak model] in
                self?.toggleCleanText()
                model?.cleanTextOn = self?.clipboardCleaner.isRunning ?? false
            },
            // Takes tracking (utm_, fbclid, share codes) out of links as soon as you copy them.
            LauncherModel.Item(symbol: "link", title: "Clean Copied Links", isToggle: true) { [weak self, weak model] in
                guard let self else { return }
                self.setCleanLinks(!self.linkCleaner.isRunning)
                model?.cleanLinksOn = self.linkCleaner.isRunning
            },
            LauncherModel.Item(symbol: "power", title: "Quit Pocket", hint: "⌘Q") { [weak self] in self?.quit() },
        ]
        model.quit = { [weak self] in self?.quit() }
        model.close = { [weak self] in self?.launcher.close() }
        let panel = LauncherPanel(model: model)
        panel.statusButton = statusItem.button
        return panel
    }

    @objc func toggleLauncher() {
        if launcher.isVisible {
            launcher.close()
        } else {
            launcher.model.refresh(cleanText: clipboardCleaner.isRunning, lyrics: lyrics.isActive)
            launcher.model.cleanLinksOn = linkCleaner.isRunning
            launcher.present()
        }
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
        if arguments.contains("--compress") { compress() }
        if let index = arguments.firstIndex(of: "--pdf") {
            // `--pdf a.pdf b.pdf` opens those files straight away.
            let files = arguments[(index + 1)...].prefix { !$0.hasPrefix("--") }.filter { FileManager.default.fileExists(atPath: $0) }
            show("pdf") { PDFStudioPanel() }
            if !files.isEmpty { (panels["pdf"] as? PDFStudioPanel)?.open(files.map { URL(fileURLWithPath: $0) }) }
        }
        if arguments.contains("--background") { removeBackground() }
        if let index = arguments.firstIndex(of: "--beautify") {
            // `--beautify picture.png` opens that picture straight away.
            let next = arguments.index(after: index)
            if next < arguments.endIndex, FileManager.default.fileExists(atPath: arguments[next]) {
                openInBeautify(URL(fileURLWithPath: arguments[next]))
            } else {
                beautify()
            }
        }
        if arguments.contains("--colors") { colorPicker() }
        if arguments.contains("--timezones") { timeZones() }
        if arguments.contains("--sketch") { sketch() }
        if arguments.contains("--lyrics") { toggleLyrics() }
        if arguments.contains("--speedtest") { speedTest() }
        if arguments.contains("--maccheck") { macCheck() }
        if arguments.contains("--screenshots") { screenshots() }
        if let index = arguments.firstIndex(of: "--photo") {
            // `--photo picture.jpg` opens that picture straight away.
            let next = arguments.index(after: index)
            if next < arguments.endIndex, FileManager.default.fileExists(atPath: arguments[next]) {
                openInPhotoEditor(URL(fileURLWithPath: arguments[next]))
            } else {
                photoEditor()
            }
        }
    }

    private func show(_ key: String, make: () -> PocketWindow) {
        let panel = panels[key] ?? make()
        panels[key] = panel
        panel.present()
    }

    @objc func download() { show("download") { DownloadPanel() } }
    @objc func blackout() { show("blackout") { BlackoutPanel() } }
    @objc func convert() { show("convert") { ConvertPanel() } }
    @objc func compress() { show("compress") { CompressPanel() } }
    @objc func sketch() { show("sketch") { SketchPanel() } }
    @objc func toggleLyrics() { lyrics.toggle() }
    @objc func speedTest() { show("speedtest") { SpeedTestPanel() } }
    @objc func macCheck() { show("maccheck") { MacCheckPanel() } }
    @objc func screenshots() { show("screenshots") { ScreenshotsPanel(library: screenshotLibrary) } }
    @objc func photoEditor() { show("photo") { PhotoEditorPanel() } }
    @objc func pdf() { show("pdf") { PDFStudioPanel() } }
    @objc func removeBackground() {
        show("background") {
            let panel = RemoveBackgroundPanel()
            panel.model.editInPhotoEditor = { [weak self] url in self?.openInPhotoEditor(url) }
            return panel
        }
    }
    @objc func beautify() { show("beautify") { BeautifyPanel() } }
    @objc func colorPicker() { show("colors") { [unowned self] in ColorPickerPanel(history: colorHistory, watcher: colorWatcher) } }
    @objc func timeZones() { show("timezones") { TimeZonePanel() } }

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

    /// Opens a picture in Beautify; the beautified copy is saved next to it, the picture itself never changes.
    func openInBeautify(_ url: URL) {
        show("beautify") { BeautifyPanel() }
        (panels["beautify"] as? BeautifyPanel)?.model.open(url)
    }

    /// Opens a picture in Photo Editor as a new project. The file itself is never changed.
    func openInPhotoEditor(_ url: URL) {
        let panel = (panels["photo"] as? PhotoEditorPanel) ?? PhotoEditorPanel()
        panels["photo"] = panel
        panel.edit(url)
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
        UserDefaults.standard.set(on, forKey: Self.cleanTextKey)
    }

    private func setCleanLinks(_ enable: Bool) {
        var on = enable
        let access = NSPasteboard.general.accessBehavior
        if on, access == .alwaysDeny {
            explainClipboardAccess()
            on = false
        } else if on, access != .alwaysAllow, enable != linkCleaner.isRunning, !Self.launching {
            // It only reads copies when macOS allows that without asking each time.
            explainClipboardAccess()
        }
        if on { linkCleaner.start() } else { linkCleaner.stop() }
        UserDefaults.standard.set(on, forKey: Self.cleanLinksKey)
    }

    private func explainClipboardAccess() {
        let alert = NSAlert()
        alert.messageText = "Pocket can’t read the clipboard"
        alert.informativeText = "To clean what you copy, allow Pocket in System Settings › Privacy & Security › Paste from Other Apps."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func quit() { NSApp.terminate(nil) }

    /// The photo being edited is saved as Pocket quits, even mid-change.
    func applicationWillTerminate(_ notification: Notification) {
        (panels["photo"] as? PhotoEditorPanel)?.saveNow()
    }
}

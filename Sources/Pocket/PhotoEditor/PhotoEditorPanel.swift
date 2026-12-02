import Cocoa
import PocketCore
import PocketPhoto
import PocketSketch
import SwiftUI
import UniformTypeIdentifiers

/// The start of Photo Editor: what to open, and the photos edited lately.
@MainActor
final class PhotoChooserModel: ObservableObject {
    @Published var projects: [PhotoProjectInfo] = []
    @Published var busy = false
    var open: () -> Void = {}
    var paste: () -> Void = {}
    var openProject: (UUID) -> Void = { _ in }
    var openFile: (URL) -> Void = { _ in }
    var remove: (UUID) -> Void = { _ in }
}

/// Before a photo is open: a Spotlight bar, the ways to bring one in, and recent projects to carry on with.
struct PhotoChooserView: View {
    @ObservedObject var model: PhotoChooserModel
    var keys = SpotlightKeyRouter()
    @State var selection = 0
    @State private var dropping = false

    static let recentCount = 6

    var items: [SpotlightItem] {
        var items = [
            SpotlightItem(id: "open", symbol: "photo", title: "Open…", detail: "a photo or picture", action: model.open),
            SpotlightItem(id: "paste", symbol: "doc.on.clipboard", title: "Paste", detail: "a copied picture or file", action: model.paste),
        ]
        for (index, project) in model.projects.prefix(Self.recentCount).enumerated() {
            items.append(SpotlightItem(
                id: project.id.uuidString, symbol: "photo",
                icon: AnyView(PhotoThumbnail(url: project.thumbnail)),
                title: project.name,
                detail: project.modified.formatted(.relative(presentation: .named)),
                section: index == 0 ? "Recent" : nil,
                menu: { AnyView(Button("Remove from Recent") { model.remove(project.id) }) },
                action: { model.openProject(project.id) }))
        }
        return items
    }

    private func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .command("v"): model.paste()
        case .command("o"): model.open()
        default:
            var selected = selection
            let used = items.handle(key, selection: &selected)
            selection = selected
            return used
        }
        return true
    }

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "camera.filters") {
                SpotlightBarText(text: dropping ? "Drop to open" : "Edit a photo")
                    .foregroundStyle(.secondary)
            } trailing: {
                if model.busy { SpotlightRing(fraction: nil) }
            }
            if !model.busy {
                SpotlightList { SpotlightItems(items: items, selection: $selection) }
                    .spotlightTransition(.panel)
            }
        }
        .spotlightMotion(model.busy)
        .spotlightMotion(selection)
        .spotlightMotion(model.projects.map(\.id))
        .fileDrop(isTargeted: $dropping) { urls in if let url = urls.first { model.openFile(url) } }
        .onAppear { keys.handler = { handle($0) } }
    }
}

/// A project's small picture, at the size of a row's symbol.
struct PhotoThumbnail: View {
    var url: URL

    var body: some View {
        Group {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").font(.system(size: 16))
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Photo Editor's two windows: the Spotlight chooser until a photo is open, then the editor itself.
/// Edits are saved as you go, so closing the window loses nothing; reopening the tool shows the same photo.
final class PhotoEditorPanel: Panel, NSWindowDelegate {
    /// Debug builds keep their own projects, so test runs never touch the ones made in the real app.
    #if DEBUG
    let projects = PhotoProjects(root: PhotoProjects.defaultRoot.deletingLastPathComponent()
        .appendingPathComponent("Photo Editor (Debug)", isDirectory: true))
    #else
    let projects = PhotoProjects()
    #endif
    private(set) var editor: PhotoEditor?
    private var canvas: PhotoCanvasView?
    private let chrome = PhotoChromeState()
    private let chooserModel = PhotoChooserModel()
    private var keyMonitor: Any?
    private var saveWork: DispatchWorkItem?
    /// Asked to be shown (and not closed since), so a newly opened photo should appear.
    private var showing = false

    private lazy var chooser: SpotlightPanel = {
        let keys = SpotlightKeyRouter()
        let chooser = SpotlightPanel(PhotoChooserView(model: chooserModel, keys: keys))
        chooser.onClose = { [weak self] in if self?.editor == nil { self?.showing = false } }
        chooser.onKey = { keys.handler($0) }
        return chooser
    }()

    init() {
        if SketchFonts.handwritingURL == nil, let font = Bundle.main.resourceURL?.appendingPathComponent("Fonts/CaveatBrush.woff") {
            SketchFonts.handwritingURL = font
        }
        super.init(title: "Photo Editor", size: NSSize(width: 1180, height: 780), resizable: true)
        window?.delegate = self
        window?.hidesOnDeactivate = false
        window?.collectionBehavior.insert(.fullScreenPrimary)
        window?.titlebarAppearsTransparent = true
        window?.titleVisibility = .hidden
        window?.styleMask.insert(.fullSizeContentView)
        window?.contentMinSize = PhotoChrome.minimumSize
        window?.setFrameAutosaveName("PocketPhotoEditor")
        chooserModel.open = { [weak self] in self?.openPicker() }
        chooserModel.paste = { [weak self] in self?.pastePhoto() }
        chooserModel.openProject = { [weak self] id in self?.openProject(id) }
        chooserModel.openFile = { [weak self] url in self?.openFile(url) }
        chooserModel.remove = { [weak self] id in
            self?.projects.delete(id)
            self?.refreshProjects()
        }
    }

    override func present() {
        showing = true
        guard let editor else {
            refreshProjects()
            chooser.present()
            return
        }
        _ = editor
        super.present()
        if let canvas { window?.makeFirstResponder(canvas) }
        startKeys()
    }

    /// Recent projects, read from disk when a photo opens or closes (not on every redraw).
    private var recentProjects: [PhotoProjectInfo] = []

    private func refreshProjects() {
        recentProjects = projects.list()
        chooserModel.projects = recentProjects
    }

    // MARK: Opening

    func openPicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openFile(url)
        }
        if let window, window.isVisible { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func openFile(_ url: URL) {
        load { try PhotoSource(url: url) }
    }

    /// Opens a copied picture, file or image link.
    func pastePhoto() {
        switch PastedDocument.read(from: .general) {
        case .file(let url):
            openFile(url)
        case .data(let data):
            load { try PhotoSource(data: data, name: "Pasted image") }
        case .link(let url):
            chooserModel.busy = true
            Task {
                do {
                    let (data, response) = try await URLSession.shared.data(from: url)
                    guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
                        throw PocketError("Couldn’t open the copied image link.")
                    }
                    chooserModel.busy = false
                    let name = url.deletingPathExtension().lastPathComponent
                    load { try PhotoSource(data: data, name: name.isEmpty ? "Pasted image" : name) }
                } catch {
                    chooserModel.busy = false
                    Dialogs.showError(error)
                }
            }
        case nil:
            Dialogs.showError(PocketError("Copy a picture or an image file, then paste it here."))
        }
    }

    func openProject(_ id: UUID) {
        guard id != editor?.projectID else { return present() }
        chooserModel.busy = true
        let projects = projects
        Task {
            defer { chooserModel.busy = false }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { try projects.load(id) }.value
                show(PhotoEditor(source: loaded.source, document: loaded.document, projectID: loaded.id, assets: loaded.assets))
            } catch {
                // Kept, never deleted: a newer Pocket may open it, and its files are still in the folder.
                Dialogs.showError(PocketError("That project couldn’t be opened. It’s still in Recent; remove it there if you don’t need it."))
            }
        }
    }

    /// Reads the picture off the main thread, then opens it as a new project.
    private func load(_ make: @escaping @Sendable () throws -> PhotoSource) {
        chooserModel.busy = true
        Task {
            defer { chooserModel.busy = false }
            do {
                let source = try await Task.detached(priority: .userInitiated) { try make() }.value
                show(PhotoEditor(source: source))
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    /// Opens a screenshot or any picture straight in the editor (Screenshots' "Edit in Photo Editor").
    func edit(_ url: URL) {
        showing = true
        openFile(url)
    }

    private func show(_ editor: PhotoEditor) {
        saveNow()
        let canvas = PhotoCanvasView(editor: editor)
        // Pictures dropped on the photo become layers; ⌘O opens a new photo.
        canvas.onDropFiles = { [weak self] urls in self?.addLayers(from: urls) }
        editor.onChange = { [weak self] in self?.scheduleSave() }
        editor.onPreview = { [weak self] in self?.scheduleSave() }
        self.editor = editor
        self.canvas = canvas
        let root = PhotoChrome(editor: editor, chrome: chrome, canvas: canvas, actions: PhotoActions(
            open: { [weak self] in self?.openPicker() },
            paste: { [weak self] in self?.pastePhoto() },
            addImage: { [weak self] in self?.addImageLayer() },
            openProject: { [weak self] id in self?.openProject(id) },
            projects: { [weak self] in self?.recentProjects ?? [] },
            save: { [weak self] data, name, type in self?.saveExport(data, name: name, type: type) },
            saveProject: { [weak self] in self?.saveProjectNow() },
            close: { [weak self] in self?.closePhoto() }
        ))
        setContent(host(root))
        window?.title = editor.name
        refreshProjects()
        #if DEBUG
        Self.applyDebugState(editor)
        if ProcessInfo.processInfo.environment["POCKET_PHOTO_EXPORT"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.chrome.showingExport = true }
        }
        #endif
        // Saved straight away, so it's in Recent even if nothing is changed.
        saveNow()
        if chooser.isVisible { chooser.close() }
        guard showing else { return }
        super.present()
        window?.makeFirstResponder(canvas)
        startKeys()
        #if DEBUG
        if ProcessInfo.processInfo.environment["POCKET_PHOTO_TYPE"] == "1",
           let text = editor.document.layers.last(where: { $0.kind == .text }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { canvas.beginEditingText(text.id) }
        }
        #endif
    }

    #if DEBUG
    /// For checking the panels by eye: `POCKET_PHOTO_TOOL=filters` opens on that tool, and
    /// `POCKET_PHOTO_DEMO=1` adds a few layers with the text selected.
    private static func applyDebugState(_ editor: PhotoEditor) {
        let environment = ProcessInfo.processInfo.environment
        if environment["POCKET_PHOTO_DEMO"] == "1" {
            let crop = editor.document.cropRect
            var arrow = editor.newLayer(.arrow)
            arrow.start = CGPoint(x: crop.width * 0.2, y: crop.height * 0.75)
            arrow.end = CGPoint(x: crop.width * 0.42, y: crop.height * 0.55)
            editor.addLayer(arrow)
            var box = editor.newLayer(.rectangle, at: CGPoint(x: crop.width * 0.7, y: crop.height * 0.3))
            box.rotation = 8
            editor.addLayer(box)
            editor.addLayer(editor.newLayer(.pixelate, at: CGPoint(x: crop.width * 0.3, y: crop.height * 0.42)))
            editor.addLayer(editor.newLayer(.highlight, at: CGPoint(x: crop.width * 0.72, y: crop.height * 0.62)))
            editor.addLayer(editor.newLayer(.redact, at: CGPoint(x: crop.width * 0.72, y: crop.height * 0.85)))
            var text = editor.newLayer(.text, at: CGPoint(x: crop.midX, y: crop.height * 0.16))
            text.text.content = "Hello from Pocket"
            editor.addLayer(text)
        }
        if environment["POCKET_PHOTO_GROUP"] == "1" {
            editor.selectedIDs = Set(editor.document.layers.filter { $0.kind == .arrow || $0.kind == .rectangle }.map(\.id))
            editor.groupSelected()
            editor.tool = .select
        }
        if let name = environment["POCKET_PHOTO_TOOL"], let tool = PhotoTool(rawValue: name) {
            editor.tool = tool
        }
    }
    #endif

    /// Saves and goes back to the chooser.
    func closePhoto() {
        saveNow()
        editor = nil
        canvas = nil
        setContent(NSView())
        window?.orderOut(nil)
        refreshProjects()
        showing = true
        chooser.present()
    }

    // MARK: Layers from files and the clipboard

    func addImageLayer() {
        guard let window, let editor else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            for url in panel.urls {
                do {
                    try editor.addImageLayer(data: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
                } catch {
                    Dialogs.showError(error)
                }
            }
        }
    }

    private func addLayers(from urls: [URL]) {
        guard let editor else { return }
        for url in urls {
            do {
                try editor.addImageLayer(data: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    /// ⌘V in the editor: layers copied in Photo Editor, or a copied picture as a new layer.
    private func pasteLayer() {
        guard let editor else { return }
        if editor.pasteLayers() { return }
        do {
            switch PastedDocument.read(from: .general) {
            case .file(let url):
                try editor.addImageLayer(data: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
            case .data(let data):
                try editor.addImageLayer(data: data, name: "Pasted image")
            default:
                NSSound.beep()
            }
        } catch {
            Dialogs.showError(error)
        }
    }

    /// ⌘C in the editor: the finished picture at full size.
    private func copyImage() {
        guard let editor else { return }
        Task {
            do {
                try PhotoComposer.copy(try await editor.renderOutput())
                chrome.flash("Copied")
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    // MARK: Saving

    private func saveExport(_ data: Data, name: String, type: UTType) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                Dialogs.reveal([url])
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Whether saving has failed since it last worked (so the alert isn't shown on every autosave).
    private var saveFailed = false

    /// Saves the project; says so (once) if it can't, so edits are never lost without a word.
    @discardableResult
    func saveNow() -> Bool {
        saveWork?.cancel()
        saveWork = nil
        guard let editor else { return true }
        do {
            try projects.save(id: editor.projectID, name: editor.name, source: editor.source, document: editor.document,
                              assets: editor.assetData, thumbnail: editor.smallPicture())
            saveFailed = false
            return true
        } catch {
            NSLog("Photo Editor couldn’t save its project: \(error.localizedDescription)")
            if !saveFailed {
                saveFailed = true
                Dialogs.showError(PocketError("Photo Editor couldn’t save your edits: \(describe(error)) Export the picture to keep it."))
            }
            return false
        }
    }

    private func saveProjectNow() {
        if saveNow() { chrome.flash("Saved") }
    }

    func windowWillClose(_ notification: Notification) {
        saveNow()
        showing = false
        stopKeys()
    }

    func windowDidResignKey(_ notification: Notification) {
        if saveWork != nil { saveNow() }
    }

    // MARK: Keys

    private func startKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func stopKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// ⌘ shortcuts. Text fields keep their own undo, copy and paste.
    private func handle(_ event: NSEvent) -> Bool {
        guard let editor, let window, event.window === window, window.attachedSheet == nil else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard modifiers.contains(.command), modifiers.isSubset(of: [.command, .shift, .option]) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let shift = modifiers.contains(.shift)
        let option = modifiers.contains(.option)
        let typing = window.firstResponder is NSText
        // ⌘[ and ⌘] (with ⇧, all the way) change the stacking order; read by key, as ⇧ changes the character.
        if !typing, !option, event.keyCode == 30 || event.keyCode == 33 {
            editor.moveSelection(up: event.keyCode == 30, toEnd: shift)
            return true
        }
        if option {
            guard key == "e", !shift, !typing else { return false }
            editor.mergeSelected()
            return true
        }
        switch key {
        case "z" where !typing:
            if shift { editor.redo() } else { editor.undo() }
        case "y" where !typing && !shift:
            editor.redo()
        case "d" where !shift && !typing, "j" where !shift && !typing:
            guard !editor.selectedIDs.isEmpty else { return false }
            editor.duplicateSelected()
        case "g" where !typing:
            if shift { editor.ungroupSelected() } else { editor.groupSelected() }
        case "a" where !typing && !shift:
            editor.selectAll()
        case "e" where !shift:
            chrome.showingExport = true
        case "s" where !shift:
            saveProjectNow()
        case "o" where !shift:
            openPicker()
        case "0" where !shift:
            editor.fit()
        case "1" where !shift:
            editor.setZoom(1)
        case "=", "+":
            editor.zoomIn()
        case "-" where !shift:
            editor.zoomOut()
        case "v" where !typing && !shift:
            pasteLayer()
        case "c" where !typing:
            // ⌘C copies the selected layers; ⇧⌘C (or ⌘C with nothing selected) the finished picture.
            if shift || !editor.copySelectedLayers() { copyImage() }
        case "w" where !shift:
            window.performClose(nil)
        default:
            return false
        }
        return true
    }
}

import AppKit
import PocketSketch

/// Owns the Sketch document's lifecycle: loading (and migrating the old tldraw drawing),
/// autosaving shortly after every change, and saving on close and quit.
@MainActor
final class SketchDocumentController {
    let store = SketchStore(folder: SketchStore.defaultFolder)
    let editor: SketchEditor
    private var saveWork: DispatchWorkItem?
    private var cameraTimer: Timer?
    private var lastSavedCamera: [String: [CGFloat]] = [:]

    /// The tldraw 1.x drawing the web version of Sketch used to save.
    static var legacyURL: URL {
        if let override = ProcessInfo.processInfo.environment["POCKET_SKETCH_LEGACY"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Pocket/sketch.json")
    }

    init() {
        if let font = Bundle.main.resourceURL?.appendingPathComponent("Fonts/CaveatBrush.woff") {
            SketchFonts.handwritingURL = font
        }
        let store = store
        let result = store.load {
            guard let data = try? Data(contentsOf: Self.legacyURL) else { return nil }
            // The old file is left untouched.
            return try? TldrawMigration.migrate(data, store: store)
        }
        editor = SketchEditor(document: result.document)
        editor.committed = { [weak self] _ in self?.scheduleSave() }
        // Camera moves aren't undoable changes, so save them on a slow timer.
        cameraTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveCameraIfMoved() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        if let notice = result.notice {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Sketch recovered your drawing"
                alert.informativeText = notice
                alert.runModal()
            }
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        do {
            try store.save(editor.document)
            lastSavedCamera = cameras()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t save your drawing"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func cameras() -> [String: [CGFloat]] {
        Dictionary(uniqueKeysWithValues: editor.document.pages.map { ($0.id, [$0.cameraX, $0.cameraY, $0.zoom]) })
    }

    private func saveCameraIfMoved() {
        if cameras() != lastSavedCamera { saveNow() }
    }
}

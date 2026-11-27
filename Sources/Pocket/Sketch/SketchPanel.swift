import Cocoa
import PocketSketch
import SwiftUI
import UniformTypeIdentifiers

/// The native Sketch window: the canvas with SwiftUI toolbars over it.
final class SketchPanel: Panel, NSWindowDelegate {
    private let controller = SketchDocumentController()
    private let canvas: SketchCanvasView
    private let chrome = SketchChromeState()

    init() {
        canvas = SketchCanvasView(editor: controller.editor, store: controller.store)
        super.init(title: "Sketch", size: NSSize(width: 1000, height: 700), resizable: true)
        window?.delegate = self
        window?.hidesOnDeactivate = false
        window?.collectionBehavior.insert(.fullScreenPrimary)
        window?.titlebarAppearsTransparent = true
        window?.titleVisibility = .hidden
        window?.styleMask.insert(.fullSizeContentView)
        canvas.showHelp = { [weak self] in self?.chrome.showingHelp.toggle() }
        canvas.showFind = { [weak self] in self?.chrome.showingFind = true }

        let root = SketchChrome(editor: controller.editor, chrome: chrome, canvas: canvas, actions: SketchActions(
            export: { [weak self] format in self?.export(format) },
            insertImage: { [weak self] in self?.insertImage() },
            copyPNG: { [weak self] in self?.canvas.copyAsPNG(nil) },
            viewSize: { [weak self] in self?.canvas.bounds.size ?? .zero }
        ))
        setContent(host(root))
    }

    override func present() {
        super.present()
        window?.makeFirstResponder(canvas)
    }

    func windowWillClose(_ notification: Notification) {
        canvas.finishTextEditing()
        controller.saveNow()
    }

    func windowDidResignKey(_ notification: Notification) {
        controller.saveNow()
    }

    // MARK: Export and images

    private func export(_ format: SketchExportFormat) {
        guard let window else { return }
        canvas.finishTextEditing()
        let editor = controller.editor
        let items = editor.selection.isEmpty ? editor.shapes : editor.selectedShapes
        guard !items.isEmpty else { return }
        let panel = NSSavePanel()
        let base = editor.selection.isEmpty ? editor.page.name : "\(editor.page.name) selection"
        panel.nameFieldStringValue = base + "." + format.rawValue.lowercased()
        panel.allowedContentTypes = [format == .png ? .png : format == .svg ? .svg : .pdf]
        let transparent = chrome.transparentExport
        canvas.syncTheme()
        let renderer = canvas.renderer
        let shapes = editor.shapes
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let data: Data? = switch format {
            case .png: SketchExport.png(items, allShapes: shapes, renderer: renderer, scale: 2, transparent: transparent)
            case .svg: SketchExport.svg(items, allShapes: shapes, renderer: renderer, transparent: transparent).data(using: .utf8)
            case .pdf: SketchExport.pdf(items, allShapes: shapes, renderer: renderer, transparent: transparent)
            }
            do {
                guard let data else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    /// Puts an image on a new page of its own (Screenshots' "Mark Up"). The image file isn't changed.
    func addImagePage(_ url: URL, name: String) {
        let editor = controller.editor
        let id = editor.addPage()
        editor.renamePage(id, to: name)
        canvas.layoutSubtreeIfNeeded()
        let center = editor.screenToPage(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        SketchClipboard.importImageFiles([url], into: editor, store: controller.store, at: center)
        editor.zoomToFit(viewSize: canvas.bounds.size)
    }

    private func insertImage() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            let center = controller.editor.screenToPage(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
            SketchClipboard.importImageFiles(panel.urls, into: controller.editor, store: controller.store, at: center)
        }
    }
}

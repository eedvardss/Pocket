import Cocoa
import PocketCore
import UniformTypeIdentifiers

@MainActor
final class BlackoutModel: ObservableObject {
    @Published private(set) var image: NSImage?
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 0
    @Published private(set) var busy = false

    /// Boxes per page, in normalised top-left coordinates.
    @Published private(set) var boxes: RedactionDocument.Boxes = [:]

    private var document: RedactionDocument?
    /// The file the document came from; nil when it was pasted.
    private var source: URL?

    /// Asks the window to resize around a newly displayed page.
    var pageSizeChanged: (NSSize) -> Void = { _ in }

    var currentBoxes: [CGRect] { boxes[page] ?? [] }
    var hasEdits: Bool { boxes.values.contains { !$0.isEmpty } }

    // MARK: Opening

    func open() {
        guard !busy, let url = Dialogs.pickFile(types: [.image, .pdf]) else { return }
        load({ try RedactionDocument(url: url) }, source: url)
    }

    func paste(from board: NSPasteboard = .general) {
        guard !busy else { return }
        switch PastedDocument.read(from: board) {
        case .file(let url):
            load({ try RedactionDocument(url: url) }, source: url)
        case .data(let data):
            load({ try RedactionDocument(data: data) }, source: nil)
        case .link(let url):
            pasteLink(url)
        case nil:
            Dialogs.showError(PocketError("Copy an image, PDF, or file, then paste it here."))
        }
    }

    private func pasteLink(_ url: URL) {
        busy = true
        Task {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw PocketError("Couldn’t open the copied image link.")
                }
                busy = false
                load({
                    do { return try RedactionDocument(data: data) } catch {
                        throw PocketError("That link points to a web page. Copy the image itself or its direct image address.")
                    }
                }, source: nil)
            } catch {
                busy = false
                Dialogs.showError(error)
            }
        }
    }

    /// Opens a document off the main thread, then shows its first page.
    func load(_ make: @escaping @Sendable () throws -> RedactionDocument, source: URL?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let document = try await Task.detached(priority: .userInitiated) { try make() }.value
                self.document = document
                self.source = source
                boxes = [:]
                pageCount = document.pageCount
                show(page: 0)
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    // MARK: Editing

    func navigate(_ step: Int) {
        let target = page + step
        guard !busy, (0..<pageCount).contains(target) else { return }
        show(page: target)
    }

    private func show(page index: Int) {
        guard let preview = document?.preview(page: index) else { return }
        page = index
        let size = NSSize(width: preview.width, height: preview.height)
        image = NSImage(cgImage: preview, size: size)
        pageSizeChanged(size)
    }

    func setBoxes(_ newBoxes: [CGRect]) {
        boxes[page] = newBoxes
    }

    func undo() {
        guard !busy, !currentBoxes.isEmpty else { return }
        boxes[page]?.removeLast()
    }

    // MARK: Saving

    func save() {
        guard !busy, let document else { return }
        let isPDF = document.kind == .pdf
        let panel = NSSavePanel()
        let baseName = source?.deletingPathExtension().lastPathComponent ?? "Pasted"
        panel.nameFieldStringValue = baseName + "-redacted." + (isPDF ? "pdf" : "png")
        panel.allowedContentTypes = isPDF ? [.pdf] : [.png]
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let boxes = boxes
        let source = source
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try document.export(boxes: boxes, to: destination, original: source)
                }.value
                Dialogs.reveal([destination])
            } catch {
                Dialogs.showError(error)
            }
        }
    }
}

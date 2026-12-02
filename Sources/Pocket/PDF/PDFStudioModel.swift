import Cocoa
import PDFKit
import PocketCore
import SwiftUI
import UniformTypeIdentifiers

/// The PDF being put together: the files opened, the pages in order, what's selected, and how it'll be saved.
@MainActor
final class PDFStudioModel: ObservableObject {
    @Published private(set) var sources: [PDFDocument] = []
    @Published private(set) var pages: [PageRef] = []
    @Published var selection: Set<UUID> = []
    @Published var name = "Document"
    @Published private(set) var busy: String?
    @Published var thumbSize: CGFloat = 150
    /// A short note that fades (Saved, Copied).
    @Published var toast: String?

    // How the file is saved.
    @Published var numberingOn = false
    @Published var numbering = PageNumbering()
    @Published var watermarkOn = false
    @Published var watermark = Watermark()
    @Published var protection = PDFProtection()
    @Published var compression: CompressionLevel?
    @Published var title = ""
    @Published var author = ""
    @Published var stripMetadata = false
    @Published var splitEvery = 1
    @Published var splitRanges = ""

    enum Mode: String { case pages = "Pages", read = "Read" }
    /// Pages to arrange, or the document to read (scroll, select and copy text).
    @Published var mode: Mode = .pages
    @Published var readFrom = 0
    /// The page shown in the reader now (follows scrolling).
    @Published var readPage = 0
    /// Bumped to make the reader jump to `readFrom`.
    @Published private(set) var jump = 0

    /// Shows a page in the reader (from the sidebar).
    func jump(to index: Int) {
        readFrom = index
        readPage = index
        jump += 1
    }
    /// Which save option is open for editing in the side panel.
    @Published var openOption: SaveOption?
    @Published var showingSplit = false
    /// 0…1 while scanned pages are being read.
    @Published private(set) var recognizing: Double?
    /// How many scanned pages are being read.
    @Published private(set) var recognizingPages = 0
    private var recognizeTask: Task<Void, Never>?
    private var scannedCache: [String: Bool] = [:]
    private var assembledCache: (pages: [PageRef], document: PDFDocument)?

    enum SaveOption: String, CaseIterable, Identifiable {
        case numbers = "Page numbers", watermark = "Watermark", password = "Password", compression = "Compression", info = "Title & author"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .numbers: "number"
            case .watermark: "seal"
            case .password: "lock"
            case .compression: "arrow.down.right.and.arrow.up.left"
            case .info: "info.circle"
            }
        }
    }

    /// What each save option is set to, in a few words.
    func summary(_ option: SaveOption) -> String {
        switch option {
        case .numbers: return numberingOn ? "\(numbering.format.rawValue), \(numbering.position.rawValue.lowercased())" : "Off"
        case .watermark: return watermarkOn && !watermark.text.isEmpty ? "“\(watermark.text)”" : "Off"
        case .password:
            if !protection.openPassword.isEmpty { return "To open" }
            if !protection.ownerPassword.isEmpty { return "Restricted" }
            return "None"
        case .compression: return compression?.title ?? "Off"
        case .info:
            let parts = [title, author].filter { !$0.isEmpty }
            return parts.isEmpty ? (stripMetadata ? "Removed" : "—") : parts.joined(separator: ", ")
        }
    }

    func isOn(_ option: SaveOption) -> Bool { summary(option) != "Off" && summary(option) != "None" && summary(option) != "—" }

    // MARK: Reading

    /// The pages as one document, for reading (made again only when the pages change).
    var assembled: PDFDocument {
        if let cache = assembledCache, cache.pages == pages { return cache.document }
        let document = PDFStudio.assemble(pages, from: sources)
        assembledCache = (pages, document)
        return document
    }

    /// Opens the reader at a page (double-click, Space).
    func read(_ ref: PageRef? = nil) {
        let target = ref ?? pages.first { selection.contains($0.id) }
        readFrom = target.flatMap { target in pages.firstIndex { $0.id == target.id } } ?? 0
        readPage = readFrom
        jump += 1
        mode = .read
    }

    // MARK: Scanned pages

    func isScanned(_ ref: PageRef) -> Bool {
        let key = "\(ref.source)-\(ref.index)"
        if let known = scannedCache[key] { return known }
        let scanned = page(ref).map(PDFStudio.isScanned) ?? false
        scannedCache[key] = scanned
        return scanned
    }

    var scannedCount: Int { pages.filter(isScanned).count }

    /// Reads the text on every scanned page and lays it over the page invisibly, so it can be selected,
    /// copied and searched. The pages look exactly the same, so it isn't an edit to undo: the pages (and
    /// the undo history) simply point at the readable copies.
    func makeTextSelectable() {
        let needed = Array(Set(pages.filter(isScanned).map(\.source))).sorted()
        guard !needed.isEmpty, recognizing == nil else { return }
        recognizing = 0
        // Copies made here, on the main thread: PDFKit can't share a document's pages between the
        // thumbnails, the window and this work at the same time.
        let documents = Unchecked(needed.map { index -> PDFDocument in
            // A protected PDF's copy would be locked again: that one is read as it is.
            guard let copy = sources[index].dataRepresentation().flatMap(PDFDocument.init(data:)), !copy.isLocked else { return sources[index] }
            return copy
        })
        recognizingPages = pages.filter(isScanned).count
        let stop = PDFStudioStop()
        recognitionStop = stop
        recognizeTask = Task {
            defer { recognizing = nil }
            do {
                let total = Double(needed.count)
                let results = try await Task.detached(priority: .userInitiated) { () -> Unchecked<[(PDFDocument, Int)]> in
                    var results: [(PDFDocument, Int)] = []
                    for (index, document) in documents.value.enumerated() {
                        let made = try PDFStudio.makeSearchable(document, progress: { fraction in
                            Task { @MainActor [weak self] in self?.recognizing = (Double(index) + fraction) / total }
                        }, cancelled: { stop.isStopped })
                        results.append((made.document, made.recognized))
                    }
                    return Unchecked(results)
                }.value
                var map: [Int: Int] = [:]
                var count = 0
                for (old, result) in zip(needed, results.value) {
                    sources.append(result.0)
                    let new = sources.count - 1
                    map[old] = new
                    count += result.1
                    // Read once: pages with no text to find (blank, or only a picture) aren't offered again.
                    for page in 0..<result.0.pageCount { scannedCache["\(new)-\(page)"] = false }
                }
                func remap(_ list: [PageRef]) -> [PageRef] {
                    list.map { ref in
                        var ref = ref
                        if let new = map[ref.source] { ref.source = new }
                        return ref
                    }
                }
                pages = remap(pages)
                undoStack = undoStack.map(remap)
                redoStack = redoStack.map(remap)
                assembledCache = nil
                if count == 0 { flash("No text was found on the scanned pages") } else { flash("Text can be selected and searched") }
            } catch is CancellationError {
                flash("Stopped")
            } catch {
                showError(error)
            }
        }
    }

    private var recognitionStop: PDFStudioStop?

    /// Stops reading text (the work checks between pages).
    func cancelRecognition() {
        recognitionStop?.stop()
        recognizeTask?.cancel()
    }

    /// Where the first file came from: saves go next to it by default.
    private(set) var firstURL: URL?
    private var anchor: UUID?
    private var undoStack: [[PageRef]] = []
    private var redoStack: [[PageRef]] = []
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    private let thumbnailQueue = DispatchQueue(label: "Pocket.PDF.thumbnails", qos: .userInitiated)
    private var loading: Set<String> = []

    var isEmpty: Bool { pages.isEmpty }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// The selected pages in order, or every page when nothing is selected.
    var targets: [PageRef] { selection.isEmpty ? pages : pages.filter { selection.contains($0.id) } }

    var status: String {
        let count = "\(pages.count) page\(pages.count == 1 ? "" : "s")"
        return selection.isEmpty ? count : "\(count) · \(selection.count) selected"
    }

    // MARK: Opening

    /// Adds PDFs and pictures, after `index` (or at the end). Locked PDFs ask for their password.
    func add(_ urls: [URL], at index: Int? = nil) {
        var added: [PageRef] = []
        for url in urls {
            var document: PDFDocument?
            if UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .pdf) == true {
                document = PDFDocument(url: url)
                if let locked = document, locked.isLocked, !unlock(locked, name: url.lastPathComponent) { continue }
            } else {
                document = PDFStudio.document(fromImage: url)
            }
            guard let document, document.pageCount > 0 else {
                showError(PocketError("“\(url.lastPathComponent)” isn’t a PDF or picture Pocket can open."))
                continue
            }
            if sources.isEmpty {
                firstURL = url
                name = url.deletingPathExtension().lastPathComponent
                if let attributes = document.documentAttributes {
                    title = attributes[PDFDocumentAttribute.titleAttribute] as? String ?? ""
                    author = attributes[PDFDocumentAttribute.authorAttribute] as? String ?? ""
                }
            }
            sources.append(document)
            let source = sources.count - 1
            // A scan: get text recognition ready while you look at it.
            if (0..<min(document.pageCount, 3)).contains(where: { document.page(at: $0).map(PDFStudio.isScanned) ?? false }) {
                PDFStudio.warmUpTextRecognition()
            }
            added += (0..<document.pageCount).map { PageRef(source: source, index: $0) }
        }
        guard !added.isEmpty else { return }
        // The first files opened start the document (nothing to undo, nothing selected); files added
        // later are selected, so they're easy to see and move.
        let first = pages.isEmpty
        change { pages in
            let at = min(index ?? pages.count, pages.count)
            pages.insert(contentsOf: added, at: at)
        }
        if first { undoStack.removeAll() }
        selection = first ? [] : Set(added.map(\.id))
        // Scanned pages: their text is read straight away, so it can be selected like any other.
        if added.contains(where: isScanned) { makeTextSelectable() }
    }

    private func unlock(_ document: PDFDocument, name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "“\(name)” is protected"
        alert.informativeText = "Enter its password to open it. Saved copies won’t need it unless you set one."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            if document.unlock(withPassword: field.stringValue) { return true }
            alert.informativeText = "That password didn’t work. Try again."
            field.stringValue = ""
        }
        return false
    }

    func showError(_ error: Error) { Dialogs.showError(error) }

    // MARK: Changing pages

    private func change(_ body: (inout [PageRef]) -> Void) {
        var next = pages
        body(&next)
        guard next != pages else { return }
        undoStack.append(pages)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        pages = next
        selection.formIntersection(Set(pages.map(\.id)))
    }

    func undo() {
        guard recognizing == nil, let previous = undoStack.popLast() else { return }
        redoStack.append(pages)
        pages = previous
        selection.formIntersection(Set(pages.map(\.id)))
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(pages)
        pages = next
    }

    /// Turns the selected pages (or all of them) a quarter.
    func rotate(clockwise: Bool) {
        let ids = Set(targets.map(\.id))
        change { pages in
            for index in pages.indices where ids.contains(pages[index].id) {
                pages[index].turns = (pages[index].turns + (clockwise ? 1 : 3)) % 4
            }
        }
    }

    func deleteSelected() {
        guard !selection.isEmpty else { return }
        let ids = selection
        change { $0.removeAll { ids.contains($0.id) } }
        selection = []
    }

    /// Copies of the selected pages, right after each.
    func duplicateSelected() {
        guard !selection.isEmpty else { return }
        var copies: Set<UUID> = []
        let ids = selection
        change { pages in
            for index in pages.indices.reversed() where ids.contains(pages[index].id) {
                let copy = PageRef(source: pages[index].source, index: pages[index].index, turns: pages[index].turns)
                copies.insert(copy.id)
                pages.insert(copy, at: index + 1)
            }
        }
        selection = copies
    }

    /// A blank page after the selection (or at the end), the size of the page before it.
    func insertBlank() {
        let after = pages.lastIndex { selection.contains($0.id) } ?? pages.count - 1
        let like = pages.indices.contains(after) ? sources[pages[after].source].page(at: pages[after].index) : nil
        sources.append(PDFStudio.blankDocument(like: like))
        let blank = PageRef(source: sources.count - 1, index: 0)
        change { $0.insert(blank, at: after + 1) }
        selection = [blank.id]
    }

    /// Moves the dragged page (with the rest of the selection, if it's part of it) to just before `target`.
    func move(_ dragged: UUID, before target: UUID) {
        let moving = selection.contains(dragged) ? selection : [dragged]
        guard !moving.contains(target) else { return }
        change { pages in
            let block = pages.filter { moving.contains($0.id) }
            pages.removeAll { moving.contains($0.id) }
            let at = pages.firstIndex { $0.id == target } ?? pages.count
            pages.insert(contentsOf: block, at: at)
        }
    }

    func moveToEnd(_ dragged: UUID) {
        let moving = selection.contains(dragged) ? selection : [dragged]
        change { pages in
            let block = pages.filter { moving.contains($0.id) }
            pages.removeAll { moving.contains($0.id) }
            pages.append(contentsOf: block)
        }
    }

    /// Click, ⌘-click (add or remove) and ⇧-click (a run from the last click).
    func click(_ id: UUID, command: Bool, shift: Bool) {
        if shift, let anchor, let from = pages.firstIndex(where: { $0.id == anchor }), let to = pages.firstIndex(where: { $0.id == id }) {
            selection.formUnion(pages[min(from, to)...max(from, to)].map(\.id))
            return
        }
        if command {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        anchor = id
    }

    func selectAll() { selection = Set(pages.map(\.id)) }

    // MARK: Thumbnails

    func thumbnail(_ ref: PageRef) -> NSImage? {
        let key = "\(ref.source)-\(ref.index)"
        if let image = thumbnails[key] { return image }
        guard !loading.contains(key), let page = sources[ref.source].page(at: ref.index) else { return nil }
        loading.insert(key)
        thumbnailQueue.async { [weak self] in
            let image = page.thumbnail(of: NSSize(width: 360, height: 460), for: .cropBox)
            DispatchQueue.main.async {
                self?.thumbnails[key] = image
                self?.loading.remove(key)
            }
        }
        return nil
    }

    func page(_ ref: PageRef) -> PDFPage? { sources[ref.source].page(at: ref.index) }

    // MARK: Saving

    var saveOptions: PDFSaveOptions {
        var options = PDFSaveOptions()
        options.numbering = numberingOn ? numbering : nil
        options.watermark = watermarkOn && !watermark.text.isEmpty ? watermark : nil
        options.protection = protection
        options.compression = compression
        options.title = title
        options.author = author
        options.stripMetadata = stripMetadata
        return options
    }

    private func chooseSave(_ suggested: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        if let folder = firstURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if let folder = firstURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Runs `work` off the main thread with a note in the window, then shows the files in Finder.
    private func run(_ note: String, _ work: @escaping @Sendable () throws -> [URL]) {
        busy = note
        Task {
            defer { busy = nil }
            do {
                let urls = try await Task.detached(priority: .userInitiated) { try work() }.value
                flash("Saved")
                Dialogs.reveal(urls)
            } catch {
                showError(error)
            }
        }
    }

    /// The whole document, a new file (the opened files are never changed).
    func save() {
        guard !pages.isEmpty, busy == nil, recognizing == nil, let url = chooseSave("\(name)\(sources.count > 1 ? "" : "-edited").pdf", type: .pdf) else { return }
        let pages = pages, sources = Unchecked(sources), options = saveOptions
        run("Saving…") {
            try PDFStudio.data(pages, from: sources.value, options: options).write(to: url, options: .atomic)
            return [url]
        }
    }

    /// The selected pages as a PDF of their own.
    func extractSelected() {
        let chosen = targets
        guard !chosen.isEmpty, busy == nil, recognizing == nil, let url = chooseSave("\(name) pages.pdf", type: .pdf) else { return }
        let sources = Unchecked(sources), options = saveOptions
        run("Saving…") {
            try PDFStudio.data(chosen, from: sources.value, options: options).write(to: url, options: .atomic)
            return [url]
        }
    }

    /// Ranges typed (if any), else every N pages.
    func split() {
        let groups: [[PageRef]]
        if !splitRanges.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let parsed = PDFStudio.ranges(splitRanges, in: pages) else {
                return showError(PocketError("Write ranges like 1-3, 5, 8- using page numbers from 1 to \(pages.count)."))
            }
            groups = parsed
        } else {
            groups = PDFStudio.chunks(pages, every: splitEvery)
        }
        guard groups.count > 1 || !splitRanges.isEmpty, let folder = chooseFolder() else { return }
        let sources = Unchecked(sources), options = saveOptions, name = name
        run("Splitting…") { try PDFStudio.split(groups, from: sources.value, name: name, into: folder, options: options) }
    }

    func exportImages(dpi: Double, jpeg: Bool) {
        let chosen = targets
        guard !chosen.isEmpty, let folder = chooseFolder() else { return }
        let sources = Unchecked(sources), name = name
        run("Exporting…") { try PDFStudio.exportImages(chosen, from: sources.value, name: name, into: folder, dpi: dpi, jpeg: jpeg) }
    }

    func exportText() {
        let chosen = targets
        guard !chosen.isEmpty, let url = chooseSave("\(name).txt", type: .plainText) else { return }
        let text = PDFStudio.text(chosen, from: sources)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            Dialogs.reveal([url])
        } catch {
            showError(error)
        }
    }

    func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PDFStudio.text(targets, from: sources), forType: .string)
        flash("Text copied")
    }

    func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }
}

/// Hands PDFKit documents to a background task (they're only read there).
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Tells background PDF work to stop, from the main thread.
final class PDFStudioStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

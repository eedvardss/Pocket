import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Copy and paste for the canvas: Pocket's own format between canvases, plus PNG and
/// plain text for other apps; pasting and dropping accepts images, image files and text.
public enum SketchClipboard {
    public static let type = NSPasteboard.PasteboardType("lv.edvards.pocket.sketch.shapes")

    private struct Payload: Codable {
        var shapes: [Shape]
        var assets: [SketchAsset]
        /// Image bytes by asset id, so pasting works even if the asset file is gone.
        var data: [String: Data]
    }

    public static func write(_ shapes: [Shape], editor: SketchEditor, renderer: SketchRenderer, store: SketchStore,
                             to board: NSPasteboard = .general) {
        guard !shapes.isEmpty else { return }
        let assetIDs = Set(shapes.compactMap(\.assetID))
        let assets = assetIDs.compactMap { editor.document.assets[$0] }
        var data: [String: Data] = [:]
        for asset in assets { data[asset.id] = try? Data(contentsOf: store.url(for: asset)) }
        board.clearContents()
        if let json = try? JSONEncoder().encode(Payload(shapes: shapes, assets: assets, data: data)) {
            board.setData(json, forType: type)
        }
        if let png = SketchExport.png(shapes, allShapes: editor.shapes, renderer: renderer, scale: 2) {
            board.setData(png, forType: .png)
        }
        let text = shapes.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty { board.setString(text, forType: .string) }
    }

    /// Pastes the best available content, centred on `point`.
    @discardableResult
    public static func paste(into editor: SketchEditor, store: SketchStore, at point: CGPoint, from board: NSPasteboard = .general) -> Bool {
        if let json = board.data(forType: type), let payload = try? JSONDecoder().decode(Payload.self, from: json) {
            var assets: [SketchAsset] = []
            for asset in payload.assets {
                if let bytes = payload.data[asset.id], let stored = try? store.addAsset(bytes) {
                    assets.append(stored)
                } else {
                    assets.append(asset)
                }
            }
            let bounds = payload.shapes.reduce(CGRect.null) { $0.union(ShapeGeometry.pageBounds($1)) }
            let offset = point - bounds.center
            let copies = SketchEditor.copies(of: payload.shapes, offset: offset)
            editor.tool = .select
            editor.add(copies, assets: assets, name: "Paste")
            return true
        }
        if importImages(from: board, into: editor, store: store, at: point) { return true }
        if let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            var shape = editor.newShape(.text, at: point, size: CGSize(width: 10, height: 10))
            shape.text = text
            shape.autoSize = true
            shape.frame.size = TextLayout.textShapeSize(shape, theme: editor.theme)
            shape.x -= shape.width / 2
            shape.y -= shape.height / 2
            editor.tool = .select
            editor.add([shape], name: "Paste")
            return true
        }
        return false
    }

    public static func canImport(_ board: NSPasteboard) -> Bool {
        !imageData(board).isEmpty
    }

    /// Adds every image on the pasteboard (data or files) as image shapes around `point`.
    @discardableResult
    public static func importImages(from board: NSPasteboard, into editor: SketchEditor, store: SketchStore, at point: CGPoint) -> Bool {
        let images = imageData(board)
        guard !images.isEmpty else { return false }
        var shapes: [Shape] = []
        var assets: [SketchAsset] = []
        for (index, data) in images.enumerated() {
            guard let asset = try? store.addAsset(data) else { continue }
            assets.append(asset)
            var size = CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
            // Retina screenshots are 2× their point size; keep everything a sensible size.
            let longest = max(size.width, size.height)
            if longest > 800 { size = CGSize(width: size.width * 800 / longest, height: size.height * 800 / longest) }
            var shape = Shape(kind: .image, frame: CGRect(x: point.x - size.width / 2 + CGFloat(index) * 24,
                                                          y: point.y - size.height / 2 + CGFloat(index) * 24,
                                                          width: size.width, height: size.height))
            shape.assetID = asset.id
            shapes.append(shape)
        }
        guard !shapes.isEmpty else { return false }
        editor.tool = .select
        editor.add(shapes, assets: assets, name: "Add Image")
        return true
    }

    /// Image bytes from files, PNG, TIFF or any image type on the pasteboard.
    static func imageData(_ board: NSPasteboard) -> [Data] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        if let urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return urls.compactMap { try? Data(contentsOf: $0) }.filter { CGImageSourceCreateWithData($0 as CFData, nil) != nil }
        }
        if let png = board.data(forType: .png) { return [png] }
        if let tiff = board.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return [png]
        }
        if let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return [png]
        }
        return []
    }
}

public extension SketchEditor {
    /// Adds shapes and the image assets they use as one undo step.
    func add(_ newShapes: [Shape], assets: [SketchAsset], name: String) {
        let index = pageIndex
        perform(name) { doc in
            for asset in assets { doc.assets[asset.id] = asset }
            doc.pages[index].shapes += newShapes
        }
        setSelection(newShapes.map(\.id))
    }
}

public extension SketchClipboard {
    /// Adds image files (Insert Image…) around `point`.
    @discardableResult
    static func importImageFiles(_ urls: [URL], into editor: SketchEditor, store: SketchStore, at point: CGPoint) -> Bool {
        let board = NSPasteboard(name: NSPasteboard.Name("pocket-import-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects(urls as [NSURL])
        return importImages(from: board, into: editor, store: store, at: point)
    }
}

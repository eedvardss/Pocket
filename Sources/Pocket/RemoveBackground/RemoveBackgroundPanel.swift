import Cocoa
import PocketCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class RemoveBackgroundModel: ObservableObject {
    /// Where the picture came from (nil when pasted).
    @Published private(set) var source: URL?
    @Published private(set) var name = ""
    @Published private(set) var original: CGImage?
    @Published private(set) var result: BackgroundRemover.Result?
    @Published private(set) var busy = false
    @Published private(set) var saved: URL?
    @Published var crop = false
    @Published var selection = 0
    @Published var dropping = false
    var editInPhotoEditor: (URL) -> Void = { _ in }
    /// Closes this window (before handing the picture to another).
    var dismiss: () -> Void = {}

    var items: [SpotlightItem] {
        guard let result, !busy else {
            guard !busy else { return [] }
            return [SpotlightItem(id: "choose", symbol: "photo", title: "Choose a Picture…", detail: "or drop or paste one",
                                  action: { [weak self] in self?.choose() }),
                    SpotlightItem(id: "paste", symbol: "doc.on.clipboard", title: "Paste", detail: "a copied picture or file",
                                  action: { [weak self] in self?.paste() })]
        }
        let how = result.method == .subject ? "Subject found by macOS" : "Plain background taken away"
        return [
            SpotlightItem(id: "save", symbol: "square.and.arrow.down", title: saved == nil ? "Save as PNG" : "Saved",
                          detail: saved?.lastPathComponent ?? (source == nil ? "choose where" : "next to the original"),
                          section: how, action: { [weak self] in self?.save() }),
            SpotlightItem(id: "copy", symbol: "doc.on.doc", title: "Copy", detail: "as a transparent PNG",
                          action: { [weak self] in self?.copy() }),
            SpotlightItem(id: "edit", symbol: "camera.filters", title: "Edit in Photo Editor",
                          action: { [weak self] in self?.edit() }),
            SpotlightItem(id: "crop", symbol: crop ? "crop" : "rectangle.dashed", title: "Crop to Subject",
                          detail: crop ? "On" : "Off", action: { [weak self] in self?.toggleCrop() }),
            SpotlightItem(id: "again", symbol: "arrow.counterclockwise", title: "Another Picture", separatorAbove: true,
                          action: { [weak self] in self?.choose() }),
        ]
    }

    func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .command("o"): choose()
        case .command("v"): paste()
        case .command("s"): save()
        case .command("c"): copy()
        default:
            var selected = selection
            let used = items.handle(key, selection: &selected)
            selection = selected
            return used
        }
        return true
    }

    func choose() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func paste() {
        switch PastedDocument.read(from: .general) {
        case .file(let url):
            open(url)
        case .data(let data) where !busy && NSBitmapImageRep(data: data)?.cgImage != nil:
            run(NSBitmapImageRep(data: data)!.cgImage!, name: "Pasted picture", source: nil)
        default:
            Dialogs.showError(PocketError("Copy a picture or an image file, then paste it here."))
        }
    }

    func open(_ url: URL) {
        guard !busy else { return }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 8192,
              ] as CFDictionary) else {
            return Dialogs.showError(PocketError("“\(url.lastPathComponent)” isn’t a picture Pocket can open."))
        }
        run(image, name: url.deletingPathExtension().lastPathComponent, source: url)
    }

    private func run(_ image: CGImage, name: String, source: URL?) {
        self.original = image
        self.name = name
        self.source = source
        process()
    }

    /// Which run is current: an older one finishing late is ignored, so a picture never ends up with
    /// another's cut-out.
    private var generation = 0

    private func process() {
        guard let original else { return }
        generation += 1
        let current = generation
        busy = true
        saved = nil
        result = nil
        let crop = crop
        Task {
            do {
                let cut = try await Task.detached(priority: .userInitiated) { try BackgroundRemover.remove(from: original, crop: crop) }.value
                guard current == generation else { return }
                result = cut
            } catch {
                guard current == generation else { return }
                Dialogs.showError(error)
            }
            busy = false
            selection = 0
        }
    }

    func toggleCrop() {
        crop.toggle()
        process()
    }

    private func png() -> Data? {
        guard let image = result?.image else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    func save() {
        guard let data = png() else { return }
        var destination: URL
        if let source {
            destination = FileNaming.unique(source.deletingLastPathComponent().appendingPathComponent(name + "-cutout.png"))
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "cutout.png"
            panel.allowedContentTypes = [.png]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        }
        do {
            // The save panel has already asked about replacing a file; next to the original, never replace.
            try data.write(to: destination, options: source == nil ? .atomic : .withoutOverwriting)
            saved = destination
            Dialogs.reveal([destination])
        } catch {
            Dialogs.showError(error)
        }
    }

    func copy() {
        guard let data = png() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
    }

    /// Opens the cut-out in Photo Editor (from a copy in Pocket's caches).
    func edit() {
        guard let data = png() else { return }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pocket/Cutouts")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = FileNaming.unique(folder.appendingPathComponent(name + "-cutout.png"))
        do {
            try data.write(to: url)
            dismiss()
            editInPhotoEditor(url)
        } catch {
            Dialogs.showError(error)
        }
    }

    /// For tests and design renders.
    func preview(name: String, original: CGImage, result: BackgroundRemover.Result) {
        self.name = name
        self.original = original
        self.result = result
    }
}

/// The cut-out on a checkerboard, so what's transparent shows.
struct CutoutPreview: View {
    var image: CGImage

    var body: some View {
        let ratio = CGFloat(image.width) / CGFloat(max(1, image.height))
        Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(ratio, contentMode: .fit)
            .background(Checkerboard())
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: 300)
            .padding(16)
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let square: CGFloat = 10
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.85)))
            for row in 0..<Int(size.height / square) + 1 {
                for column in 0..<Int(size.width / square) + 1 where (row + column) % 2 == 0 {
                    context.fill(Path(CGRect(x: CGFloat(column) * square, y: CGFloat(row) * square, width: square, height: square)),
                                 with: .color(Color(white: 0.72)))
                }
            }
        }
    }
}

struct RemoveBackgroundView: View {
    @ObservedObject var model: RemoveBackgroundModel

    private var barText: String {
        if model.dropping { return "Drop to cut out" }
        if model.busy { return "Cutting out \(model.name)…" }
        if model.result != nil { return model.name }
        return "Remove a picture’s background"
    }

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "person.and.background.dotted") {
                SpotlightBarText(text: barText)
                    .foregroundStyle(model.result == nil ? .secondary : .primary)
            } trailing: {
                if model.busy { SpotlightRing(fraction: nil) }
            }
            if let result = model.result, !model.busy {
                CutoutPreview(image: result.image)
                    .frame(width: Spot.width)
                    .spotlightSurface(cornerRadius: Spot.panelRadius)
                    .spotlightTransition(.panel)
            }
            if !model.busy {
                SpotlightList { SpotlightItems(items: model.items, selection: $model.selection) }
                    .spotlightTransition(.panel)
            }
        }
        .spotlightMotion(model.busy)
        .spotlightMotion(model.result == nil)
        .spotlightMotion(model.selection)
        .fileDrop(isTargeted: $model.dropping) { urls in if let url = urls.first { model.open(url) } }
    }
}

final class RemoveBackgroundPanel: SpotlightPanel {
    let model = RemoveBackgroundModel()

    init() {
        super.init(RemoveBackgroundView(model: model))
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
        model.dismiss = { [weak self] in self?.close() }
    }
}

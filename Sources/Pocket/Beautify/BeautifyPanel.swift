import Cocoa
import PocketCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BeautifyModel: ObservableObject {
    /// Where the picture came from (nil when pasted).
    @Published private(set) var source: URL?
    @Published private(set) var name = ""
    @Published private(set) var original: CGImage?
    /// The picture as it will look, made from a smaller copy so changes show at once.
    @Published private(set) var preview: CGImage?
    @Published private(set) var swatches: [BeautifyStyle.Backdrop: CGImage] = [:]
    @Published private(set) var saved: URL?
    @Published private(set) var copied = false
    @Published private(set) var busy = false
    @Published var selection = 0
    @Published var dropping = false
    @Published var style: BeautifyStyle {
        didSet {
            guard style != oldValue else { return }
            if style.seed != oldValue.seed, let small {
                swatches[.random] = Beautifier.swatch(.random, picture: small, seed: style.seed)
            }
            if let data = try? JSONEncoder().encode(style) { defaults.set(data, forKey: Self.styleKey) }
            saved = nil
            copied = false
            renderPreview()
        }
    }

    static let styleKey = "beautifyStyle"
    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    private var small: CGImage?

    init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        style = defaults.data(forKey: Self.styleKey).flatMap { try? JSONDecoder().decode(BeautifyStyle.self, from: $0) } ?? BeautifyStyle()
    }

    func nextBackdrop() { style.backdrop = next(style.backdrop) }
    func nextPadding() { style.padding = next(style.padding) }
    func nextSize() { style.size = next(style.size) }
    func nextCorners() { style.corners = next(style.corners) }

    /// A new random backdrop (and switches to it).
    func shuffle() {
        var updated = style
        updated.backdrop = .random
        updated.seed = UInt64.random(in: 1...UInt64.max)
        style = updated
    }

    /// Choosing the random backdrop again draws a new one.
    func choose(_ backdrop: BeautifyStyle.Backdrop) {
        if backdrop == .random && style.backdrop == .random { shuffle() } else { style.backdrop = backdrop }
    }

    private func next<T: CaseIterable & Equatable>(_ value: T) -> T {
        let all = Array(T.allCases)
        return all[((all.firstIndex(of: value) ?? 0) + 1) % all.count]
    }

    var items: [SpotlightItem] {
        guard original != nil else {
            let choose = SpotlightItem(id: "choose", symbol: "photo", title: "Choose a Picture…", detail: "or drop one here",
                                       action: { [weak self] in self?.choose() })
            let paste = SpotlightItem(id: "paste", symbol: "doc.on.clipboard", title: "Paste",
                                      detail: clipboardHasPicture ? "the picture you copied" : "a copied screenshot or file",
                                      action: { [weak self] in self?.paste() })
            // Something just copied is the likeliest thing to beautify, so ↩ pastes it.
            return clipboardHasPicture ? [paste, choose] : [choose, paste]
        }
        return [
            SpotlightItem(id: "copy", symbol: copied ? "checkmark" : "doc.on.doc", title: copied ? "Copied" : "Copy",
                          detail: "as a PNG, ready to paste", action: { [weak self] in self?.copy() }),
            SpotlightItem(id: "save", symbol: "square.and.arrow.down", title: saved == nil ? "Save as PNG" : "Saved",
                          detail: saved?.lastPathComponent ?? (source == nil ? "choose where" : "next to the original"),
                          action: { [weak self] in self?.save() }),
            SpotlightItem(id: "again", symbol: "arrow.counterclockwise", title: "Another Picture",
                          detail: "or paste one with ⌘V", separatorAbove: true, action: { [weak self] in self?.startOver() }),
        ]
    }

    func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .command("o"): choose()
        case .command("v"): paste()
        case .command("s"): save()
        case .command("c"): copy()
        case .escape where original != nil:
            // Esc puts this picture away first; a second Esc closes the window.
            startOver()
        // Single keys change the style (shown on the controls' tooltips).
        case .typed(let key) where original != nil && ["b", "n", "p", "s", "r", "d"].contains(key.lowercased()):
            switch key.lowercased() {
            case "b": nextBackdrop()
            case "p": nextPadding()
            case "s": nextSize()
            case "n": shuffle()
            case "r": nextCorners()
            default: style.shadow.toggle()
            }
        default:
            var selected = selection
            let used = items.handle(key, selection: &selected)
            selection = selected
            return used
        }
        return true
    }

    // MARK: Opening

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    /// Whether the clipboard holds a picture or a file (only its kinds are looked at, never its contents).
    var clipboardHasPicture: Bool {
        pasteboard.availableType(from: [.png, .tiff, .fileURL]) != nil
    }

    /// Back to the start, to paste, drop or choose another picture.
    func startOver() {
        generation += 1
        original = nil
        preview = nil
        small = nil
        swatches = [:]
        name = ""
        source = nil
        saved = nil
        copied = false
        selection = 0
    }

    func paste() {
        switch PastedDocument.read(from: pasteboard) {
        case .file(let url):
            open(url)
        case .data(let data) where NSBitmapImageRep(data: data)?.cgImage != nil:
            show(NSBitmapImageRep(data: data)!.cgImage!, name: "Screenshot", source: nil)
        default:
            Dialogs.showError(PocketError("Copy a screenshot or a picture, then paste it here."))
        }
    }

    func open(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            return Dialogs.showError(PocketError("“\(url.lastPathComponent)” isn’t a picture Pocket can open."))
        }
        show(image, name: url.deletingPathExtension().lastPathComponent, source: url)
    }

    /// Shows a picture with the current style (also for tests and design renders).
    func show(_ image: CGImage, name: String, source: URL?) {
        original = image
        self.name = name
        self.source = source
        saved = nil
        copied = false
        selection = 0
        let small = Beautifier.scaled(image, longest: 1100)
        self.small = small
        swatches = Dictionary(uniqueKeysWithValues: BeautifyStyle.Backdrop.allCases.compactMap { backdrop in
            Beautifier.swatch(backdrop, picture: small, seed: style.seed).map { (backdrop, $0) }
        })
        // The first preview is made straight away, so the window never opens empty.
        preview = Beautifier.render(small, style: style)
    }

    /// Which preview is current: an older one finishing late is dropped.
    private var generation = 0

    private func renderPreview() {
        guard let small else { return }
        generation += 1
        let current = generation, style = style
        Task {
            let image = await Task.detached(priority: .userInitiated) { Beautifier.render(small, style: style) }.value
            guard current == generation else { return }
            preview = image
        }
    }

    // MARK: Results

    /// The finished picture at full size, as PNG.
    private func png() async -> Data? {
        guard let original else { return nil }
        busy = true
        defer { busy = false }
        let style = style
        let image = await Task.detached(priority: .userInitiated) { Beautifier.render(original, style: style) }.value
        return image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    func copy() {
        guard original != nil, !busy else { return }
        Task {
            guard let data = await png() else { return }
            pasteboard.clearContents()
            pasteboard.setData(data, forType: .png)
            copied = true
        }
    }

    func save() {
        guard original != nil, !busy else { return }
        var destination: URL
        if let source {
            destination = FileNaming.unique(source.deletingLastPathComponent().appendingPathComponent(name + "-beautified.png"))
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(name)-beautified.png"
            panel.allowedContentTypes = [.png]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        }
        let replacing = source == nil
        Task {
            guard let data = await png() else { return }
            do {
                // The save panel has already asked about replacing a file; next to the original, never replace.
                try data.write(to: destination, options: replacing ? .atomic : .withoutOverwriting)
                saved = destination
                Dialogs.reveal([destination])
            } catch {
                Dialogs.showError(error)
            }
        }
    }
}

/// The finished look, with the backgrounds and the style underneath.
struct BeautifyPreview: View {
    @ObservedObject var model: BeautifyModel

    /// Room for the picture: as much as the screen leaves under everything else, so it's never squeezed out.
    static var pictureHeight: CGFloat {
        guard let screen = NSScreen.main else { return 280 }
        let below = screen.frame.height * 0.8 - (screen.visibleFrame.minY - screen.frame.minY)
        return min(320, max(150, below - 420))
    }

    var body: some View {
        VStack(spacing: 12) {
            if let preview = model.preview {
                let ratio = CGFloat(preview.width) / CGFloat(max(1, preview.height))
                let width = Spot.width - 32
                let height = min(Self.pictureHeight, width / ratio)
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(ratio, contentMode: .fit)
                    .background { if model.style.backdrop == .clear { Checkerboard() } }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(width: width, height: height)
                    .accessibilityLabel("Preview of \(model.name)")
            }
            HStack(spacing: 8) {
                ForEach(BeautifyStyle.Backdrop.allCases, id: \.self) { backdrop in swatch(backdrop) }
            }
            HStack(spacing: 8) {
                chip("square.dashed", "Padding", model.style.padding.title, help: "Padding (P)", on: true,
                     options: BeautifyStyle.Padding.allCases.map { padding in (padding.title, model.style.padding == padding, { model.style.padding = padding }) }) {
                    model.nextPadding()
                }
                chip("aspectratio", "Size", model.style.size.title, help: "Size (S)", on: true,
                     options: BeautifyStyle.Size.allCases.map { size in (size.title, model.style.size == size, { model.style.size = size }) }) {
                    model.nextSize()
                }
                chip("app", "Corners", model.style.corners.title, help: "How round the corners are (R)", on: model.style.corners != .none,
                     options: BeautifyStyle.Corners.allCases.map { corners in (corners.title, model.style.corners == corners, { model.style.corners = corners }) }) {
                    model.nextCorners()
                }
                chip("square.filled.on.square", "Shadow", nil, help: "Shadow (D)", on: model.style.shadow, options: []) {
                    model.style.shadow.toggle()
                }
            }
        }
        .padding(16)
    }

    private func swatch(_ backdrop: BeautifyStyle.Backdrop) -> some View {
        let chosen = model.style.backdrop == backdrop
        return Button { model.choose(backdrop) } label: {
            ZStack {
                if backdrop == .clear { Checkerboard() }
                if let image = model.swatches[backdrop] { Image(decorative: image, scale: 1).resizable() }
                if backdrop == .random {
                    Image(systemName: "dice.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                }
            }
            .frame(width: 24, height: 24)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1))
            .padding(3)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: chosen ? 2 : 0))
        }
        .buttonStyle(.plain)
        .help(backdrop == .random ? "Random: click again for another (N)" : "\(backdrop.title) (B for the next)")
        .accessibilityLabel(backdrop.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// A small switch or stepper: what it is and how it's set, lit when on. A click steps to the next setting;
    /// a right-click lists them all.
    private func chip(_ symbol: String, _ title: String, _ value: String?, help: String, on: Bool,
                      options: [(title: String, chosen: Bool, pick: () -> Void)], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium))
                if let value {
                    Text(value).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(on ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(.primary.opacity(on ? 0.12 : 0.04)))
            .overlay(Capsule().strokeBorder(.primary.opacity(on ? 0 : 0.12), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .contextMenu {
            ForEach(options.indices, id: \.self) { index in
                Button { options[index].pick() } label: {
                    if options[index].chosen { Label(options[index].title, systemImage: "checkmark") } else { Text(options[index].title) }
                }
            }
        }
        .accessibilityValue(value ?? (on ? "On" : "Off"))
    }
}

struct BeautifyView: View {
    @ObservedObject var model: BeautifyModel

    private var barText: String {
        if model.dropping { return "Drop to beautify" }
        if model.original != nil { return model.name }
        return "Beautify a screenshot"
    }

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "sparkles.rectangle.stack") {
                SpotlightBarText(text: barText)
                    .foregroundStyle(model.original == nil ? .secondary : .primary)
            } trailing: {
                if model.busy { SpotlightRing(fraction: nil) }
            }
            if model.original != nil {
                BeautifyPreview(model: model)
                    .frame(width: Spot.width)
                    .spotlightSurface(cornerRadius: Spot.panelRadius)
                    .spotlightTransition(.panel)
            }
            SpotlightList { SpotlightItems(items: model.items, selection: $model.selection) }
                .spotlightTransition(.panel)
        }
        .spotlightMotion(model.original == nil)
        .spotlightMotion(model.selection)
        .fileDrop(isTargeted: $model.dropping) { urls in if let url = urls.first { model.open(url) } }
    }
}

final class BeautifyPanel: SpotlightPanel {
    let model = BeautifyModel()

    init() {
        super.init(BeautifyView(model: model))
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
    }
}

import Cocoa
import SwiftUI

/// Shows the page and lets the user drag out rectangles over it.
final class BlackoutCanvas: NSView {
    var image: NSImage?
    var boxes: [CGRect] = []
    var changed: ([CGRect]) -> Void = { _ in }
    private var dragOrigin: NSPoint?

    override var isFlipped: Bool { true }

    /// Where the page is drawn: scaled to fit and centred.
    private var imageRect: NSRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = imageRect
        image?.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSColor.black.setFill()
        for box in boxes {
            NSRect(
                x: frame.minX + box.minX * frame.width,
                y: frame.minY + box.minY * frame.height,
                width: box.width * frame.width,
                height: box.height * frame.height
            ).fill()
        }
    }

    /// The mouse position in normalised page coordinates, clamped to the page.
    private func normalisedPoint(_ event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        let frame = imageRect
        return NSPoint(
            x: min(1, max(0, (point.x - frame.minX) / frame.width)),
            y: min(1, max(0, (point.y - frame.minY) / frame.height))
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard image != nil, imageRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        dragOrigin = normalisedPoint(event)
        boxes.append(.zero)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragOrigin else { return }
        let end = normalisedPoint(event)
        boxes[boxes.count - 1] = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(start.x - end.x),
            height: abs(start.y - end.y)
        )
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        mouseDragged(with: event)
        dragOrigin = nil
        // Ignore clicks that didn't drag out a real rectangle.
        boxes.removeAll { $0.width < 0.001 || $0.height < 0.001 }
        changed(boxes)
    }
}

struct RedactionSurface: NSViewRepresentable {
    @ObservedObject var model: BlackoutModel

    func makeNSView(context: Context) -> BlackoutCanvas {
        let canvas = BlackoutCanvas()
        canvas.wantsLayer = true
        canvas.layer?.cornerRadius = 12
        canvas.layer?.cornerCurve = .continuous
        canvas.layer?.masksToBounds = true
        canvas.setAccessibilityLabel("Document. Draw rectangles to redact.")
        return canvas
    }

    func updateNSView(_ canvas: BlackoutCanvas, context: Context) {
        canvas.image = model.image
        canvas.boxes = model.currentBoxes
        canvas.changed = { [weak model] boxes in model?.setBoxes(boxes) }
        canvas.needsDisplay = true
    }
}

/// Before a document is open: a Spotlight bar and the two ways to bring one in.
struct BlackoutChooserView: View {
    @ObservedObject var model: BlackoutModel
    var keys = SpotlightKeyRouter()
    @State var selection = 0

    var items: [SpotlightItem] {
        [SpotlightItem(id: "open", symbol: "doc", title: "Open…", action: model.open),
         SpotlightItem(id: "paste", symbol: "doc.on.clipboard", title: "Paste", detail: "an image, PDF or link", action: { model.paste() })]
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
            SpotlightBar(symbol: "eye.slash") {
                SpotlightBarText(text: "Black out a document or picture")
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
        .onAppear { keys.handler = { handle($0) } }
    }
}

/// The open document in a frame of Spotlight glass, its tools along the bottom.
struct BlackoutView: View {
    @ObservedObject var model: BlackoutModel
    static let toolbarHeight: CGFloat = 60
    /// Glass around the page.
    static let margin: CGFloat = 14

    var body: some View {
        VStack(spacing: 0) {
            page
                .padding([.horizontal, .top], Self.margin)
            BlackoutToolbar(model: model)
                .frame(height: Self.toolbarHeight)
        }
        .frame(minWidth: BlackoutPanel.loadedMinimumSize.width, minHeight: BlackoutPanel.loadedMinimumSize.height)
        .spotlightSurface(cornerRadius: Spot.panelRadius, depth: .tight)
    }

    @ViewBuilder private var page: some View {
        RedactionSurface(model: model)
            .allowsHitTesting(!model.busy)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

/// Open, pages, undo, save, on the frame's glass. Icons only; their shortcuts are in the help tags.
struct BlackoutToolbar: View {
    @ObservedObject var model: BlackoutModel

    var body: some View {
        HStack(spacing: 6) {
            tool("doc", "Open another (⌘O)") { model.open() }
                .keyboardShortcut("o", modifiers: .command)
            if model.pageCount > 1 {
                Divider().frame(height: 20).padding(.horizontal, 4)
                tool("chevron.left", "Previous page") { model.navigate(-1) }
                    .disabled(model.page == 0)
                Text("\(model.page + 1) / \(model.pageCount)")
                    .font(.system(size: 14, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                tool("chevron.right", "Next page") { model.navigate(1) }
                    .disabled(model.page + 1 == model.pageCount)
                Divider().frame(height: 20).padding(.horizontal, 4)
            }
            tool("arrow.uturn.backward", "Undo (⌘Z)") { model.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(model.currentBoxes.isEmpty)
            if model.busy {
                ProgressView().controlSize(.small).frame(width: 36)
            } else {
                tool("square.and.arrow.down", "Save a blacked-out copy (⌘S)") { model.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.hasEdits)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .disabled(model.busy)
    }

    private func tool(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Sends Command-V to the model even when no text field has focus.
final class PasteHost: NSHostingView<BlackoutView> {
    var onPaste: () -> Void = {}
    var onEscape: () -> Void = {}

    override func cancelOperation(_ sender: Any?) { onEscape() }

    override var acceptsFirstResponder: Bool { true }

    @objc func paste(_ sender: Any?) { onPaste() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        if event.type == .keyDown,
           modifiers == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           window?.attachedSheet == nil {
            onPaste()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Blackout's two windows: the Spotlight chooser until a document is open, then the document itself in a
/// window without a title bar, sized to the page.
final class BlackoutPanel: Panel {
    let model = BlackoutModel()
    private let pasteHost: PasteHost
    private lazy var chooser: SpotlightPanel = {
        let keys = SpotlightKeyRouter()
        let chooser = SpotlightPanel(BlackoutChooserView(model: model, keys: keys))
        chooser.onClose = { [weak self] in if self?.model.image == nil { self?.showing = false } }
        chooser.onKey = { keys.handler($0) }
        return chooser
    }()

    /// Asked to be shown (and not closed since), so a loaded document should appear.
    private var showing = false

    init() {
        pasteHost = PasteHost(rootView: BlackoutView(model: model))
        pasteHost.sizingOptions = [.minSize]
        super.init(title: "Blackout", size: NSSize(width: 640, height: 480), resizable: true)
        window?.titleVisibility = .hidden
        window?.titlebarAppearsTransparent = true
        window?.styleMask.insert(.fullSizeContentView)
        // Only the glass frame shows; the window around it is clear.
        window?.isOpaque = false
        window?.backgroundColor = .clear
        window?.isMovableByWindowBackground = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(button)?.isHidden = true
        }
        setContent(pasteHost)
        window?.initialFirstResponder = pasteHost
        pasteHost.onPaste = { [weak model] in model?.paste() }
        pasteHost.onEscape = { [weak self] in self?.close() }
        model.pageSizeChanged = { [weak self] size in self?.fit(pageSize: size) }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showing = false }
        }
    }

    override func present() {
        showing = true
        guard model.image != nil else {
            chooser.present()
            return
        }
        super.present()
        window?.makeFirstResponder(pasteHost)
    }

    /// Narrowest the window may get once a document is open, so the toolbar never overflows.
    static let loadedMinimumSize = NSSize(width: 380, height: 220)

    /// Resizes the window around the page, up to 80% of the screen, and shows it in place of the chooser.
    private func fit(pageSize: NSSize) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let toolbarHeight = BlackoutView.toolbarHeight, margin = BlackoutView.margin
        let visible = screen.visibleFrame
        let scale = min(1, min(visible.width * 0.8 / pageSize.width, (visible.height * 0.8 - 90) / pageSize.height))
        window.setContentSize(NSSize(
            width: max(Self.loadedMinimumSize.width, pageSize.width * scale + margin * 2),
            height: pageSize.height * scale + margin + toolbarHeight
        ))
        window.center()
        guard showing else { return }
        if chooser.isVisible { chooser.close() }
        if !window.isVisible { super.present() }
        window.makeFirstResponder(pasteHost)
    }
}

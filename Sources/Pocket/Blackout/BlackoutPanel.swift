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

struct BlackoutView: View {
    @ObservedObject var model: BlackoutModel

    var body: some View {
        if model.image == nil {
            ZStack {
                if model.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Open", action: model.open)
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
            }
            .frame(minWidth: 280, maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                toolbar
                RedactionSurface(model: model)
                    .allowsHitTesting(!model.busy)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: BlackoutPanel.loadedMinimumSize.width, minHeight: BlackoutPanel.loadedMinimumSize.height)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button("Open", action: model.open)
            if model.pageCount > 1 {
                Button { model.navigate(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(model.page == 0)
                    .help("Previous page")
                Text("\(model.page + 1) / \(model.pageCount)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { model.navigate(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(model.page + 1 == model.pageCount)
                    .help("Next page")
            }
            Spacer(minLength: 8)
            if model.busy {
                ProgressView().controlSize(.small)
            }
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(model.currentBoxes.isEmpty)
                .help("Undo")
            Button("Save", action: model.save)
                .disabled(!model.hasEdits)
        }
        .buttonStyle(.glass)
        .controlSize(.regular)
        .padding(.horizontal, 10)
        .frame(height: 44)
        .disabled(model.busy)
    }
}

/// Sends Command-V to the model even when no text field has focus.
final class PasteHost: NSHostingView<BlackoutView> {
    var onPaste: () -> Void = {}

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

final class BlackoutPanel: Panel {
    let model = BlackoutModel()
    private let pasteHost: PasteHost

    init() {
        pasteHost = PasteHost(rootView: BlackoutView(model: model))
        pasteHost.sizingOptions = [.minSize]
        super.init(title: "Blackout", size: NSSize(width: 280, height: 150), resizable: true)
        setContent(pasteHost)
        window?.initialFirstResponder = pasteHost
        pasteHost.onPaste = { [weak model] in model?.paste() }
        model.pageSizeChanged = { [weak self] size in self?.fit(pageSize: size) }
    }

    override func present() {
        super.present()
        window?.makeFirstResponder(pasteHost)
    }

    /// Narrowest the window may get once a document is open, so the toolbar never overflows.
    static let loadedMinimumSize = NSSize(width: 380, height: 220)

    /// Resizes the window around the page, up to 80% of the screen.
    private func fit(pageSize: NSSize) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let toolbarHeight: CGFloat = 44
        let visible = screen.visibleFrame
        let scale = min(1, min(visible.width * 0.8 / pageSize.width, (visible.height * 0.8 - 70) / pageSize.height))
        window.setContentSize(NSSize(
            width: max(Self.loadedMinimumSize.width, pageSize.width * scale),
            height: pageSize.height * scale + toolbarHeight
        ))
        window.center()
        window.makeFirstResponder(pasteHost)
    }
}

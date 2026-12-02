import AppKit
import Combine

/// The photo and its layers, drawn with Core Graphics, and every mouse and key interaction on them.
public final class PhotoCanvasView: NSView, NSTextViewDelegate {
    public let editor: PhotoEditor
    /// Image files dropped on the canvas.
    public var onDropFiles: ([URL]) -> Void = { _ in }

    private var observer: AnyCancellable?
    private var drag: Drag?
    private var dragKey = "drag"
    private var downPoint: CGPoint = .zero
    private var moved = false
    private var hover: CGPoint?
    private var trackingArea: NSTrackingArea?
    /// Typing into a text layer right on the photo.
    private var inlineText: InlineTextView?
    public private(set) var editingTextID: UUID?
    private var inlineStyleKey: String?
    /// The layer under the pointer, outlined lightly.
    private var hoverID: UUID?
    /// Snapping guides shown while moving, in oriented pixels.
    private var guides: [(vertical: Bool, value: CGFloat)] = []
    /// The box being dragged out to select layers, in view points.
    private var marquee: CGRect?

    enum CropHandle: Equatable {
        /// 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left.
        case corner(Int)
        /// 0 top, 1 right, 2 bottom, 3 left.
        case edge(Int)
        case move
    }

    private enum Drag {
        case pan(last: CGPoint)
        /// The selected layers as they were, where the drag started, and their box then.
        case move(start: [UUID: PhotoLayer], origin: CGPoint, box: CGRect)
        /// Handles 0–3 are corners, 4–7 the middles of the top, right, bottom and left edges.
        case resize(id: UUID, handle: Int, start: PhotoLayer)
        case rotate(id: UUID, center: CGPoint)
        case marquee(origin: CGPoint, initial: Set<UUID>)
        case endpoint(id: UUID, isStart: Bool)
        case scaleText(id: UUID, startDistance: CGFloat, startSize: Double)
        case create(id: UUID, origin: CGPoint)
        case brush(id: UUID)
        /// Each drawing being rubbed out, and the turn to undo for it: a rotated drawing's strokes are in
        /// its own unrotated space.
        case erase(turns: [UUID: (center: CGPoint, degrees: Double)])
        case crop(handle: CropHandle, start: CGRect, origin: CGPoint)
    }

    public init(editor: PhotoEditor) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        observer = editor.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            needsDisplay = true
            DispatchQueue.main.async {
                self.window?.invalidateCursorRects(for: self)
                self.syncInlineText()
            }
        }
        setAccessibilityRole(.image)
        setAccessibilityLabel("Photo")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Created in code") }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        editor.setViewSize(newSize)
    }

    public static let backdrop = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.085, alpha: 1) : NSColor(white: 0.925, alpha: 1)
    }

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Self.backdrop.setFill()
        bounds.fill()

        var document = editor.document
        // The text being typed is shown by the text view; only its background box is drawn here.
        if let id = editingTextID, let index = document.layers.firstIndex(where: { $0.id == id }) {
            document.layers[index].text.color.a = 0
            document.layers[index].text.outline = nil
            document.layers[index].text.shadow = false
        }
        let cropping = editor.tool == .crop
        let display = CGRect(origin: .zero, size: editor.displaySize)
        let onScreen = display.applying(editor.displayTransform)
        let radius = cropping ? 0 : document.corner * editor.zoom
        let outline = CGPath(roundedRect: onScreen, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // A soft shadow, then a checkerboard where the picture is see-through.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 6), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(outline)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fillPath()
        context.restoreGState()
        drawCheckerboard(in: onScreen, clip: outline, context: context)

        context.saveGState()
        context.concatenate(editor.displayTransform)
        context.interpolationQuality = drag == nil ? .high : .medium
        let assets = editor.assets
        let photo = editor.comparing ? (editor.originalPreview ?? editor.preview) : editor.preview
        if cropping {
            if let photo { LayerRenderer.drawImage(photo, in: display, context: context) }
            let backing = photo.map { LayerRenderer.Backing(image: $0, rect: display) }
            LayerRenderer.draw(document.layers, groups: document.allGroups, in: context, assets: { assets[$0] }, backing: backing)
        } else {
            let photoRect = document.orientedBounds.applying(document.orientedToOutput)
            PhotoComposer.drawOutput(document, photo: photo, photoRect: photoRect, in: context, assets: { assets[$0] })
        }
        context.restoreGState()

        if cropping {
            drawCropOverlay(context)
        } else {
            drawHover(context)
            drawSelection(context)
            drawGuides(context)
            drawMarquee(context)
        }
        drawBrushPreview(context)
        if editor.comparing { drawLabel("Original", at: CGPoint(x: onScreen.minX + 12, y: onScreen.minY + 12), anchor: .topLeft, context) }
    }

    private func drawCheckerboard(in rect: CGRect, clip: CGPath, context: CGContext) {
        context.saveGState()
        context.addPath(clip)
        context.clip()
        context.setFillColor(CGColor(gray: 0.86, alpha: 1))
        context.fill(rect)
        context.setFillColor(CGColor(gray: 0.74, alpha: 1))
        let size: CGFloat = 8
        let visible = rect.intersection(bounds)
        guard !visible.isNull else { context.restoreGState(); return }
        var y = rect.minY + ((visible.minY - rect.minY) / size).rounded(.down) * size
        while y < visible.maxY {
            var x = rect.minX + ((visible.minX - rect.minX) / size).rounded(.down) * size
            while x < visible.maxX {
                if (Int(((x - rect.minX) / size).rounded()) + Int(((y - rect.minY) / size).rounded())) % 2 == 0 {
                    context.fill(CGRect(x: x, y: y, width: size, height: size))
                }
                x += size
            }
            y += size
        }
        context.restoreGState()
    }

    private var accent: CGColor { NSColor.controlAccentColor.cgColor }

    /// Layers whose boxes can be stretched from the sides.
    static func hasEdgeHandles(_ kind: PhotoLayer.Kind) -> Bool {
        [.rectangle, .ellipse, .image, .redact, .pixelate, .highlight].contains(kind)
    }

    static func canRotate(_ kind: PhotoLayer.Kind) -> Bool {
        [.rectangle, .ellipse, .image, .text, .drawing].contains(kind)
    }

    private func outline(_ layer: PhotoLayer, width: CGFloat, alpha: CGFloat, _ context: CGContext) {
        context.saveGState()
        context.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(alpha).cgColor)
        context.setLineWidth(width)
        if layer.kind == .arrow || layer.kind == .line {
            context.move(to: editor.viewPoint(fromOriented: layer.start))
            context.addLine(to: editor.viewPoint(fromOriented: layer.end))
        } else {
            context.addLines(between: LayerRenderer.corners(of: layer).map { editor.viewPoint(fromOriented: $0) })
            context.closePath()
        }
        context.strokePath()
        context.restoreGState()
    }

    private func drawHover(_ context: CGContext) {
        guard let hoverID, !editor.selectedIDs.contains(hoverID), drag == nil, let layer = editor.layer(hoverID) else { return }
        let layers = layer.group.map { editor.document.members(of: $0) } ?? [layer]
        for member in layers where member.visible { outline(member, width: 1, alpha: 0.7, context) }
    }

    /// The selected layer's handles, or a box around several.
    private func drawSelection(_ context: CGContext) {
        let selected = editor.selectedLayers.filter { editor.document.isVisible($0) }
        guard !selected.isEmpty else { return }
        if selected.count > 1 || editor.selectedLayer == nil {
            for layer in selected { outline(layer, width: 1, alpha: 0.8, context) }
            let box = editor.bounds(of: selected)
            guard !box.isNull else { return }
            let onScreen = CGRect(origin: editor.viewPoint(fromOriented: box.origin),
                                  size: CGSize(width: box.width * editor.zoom, height: box.height * editor.zoom))
            context.saveGState()
            context.setStrokeColor(accent)
            context.setLineWidth(1.5)
            context.stroke(onScreen.insetBy(dx: -3, dy: -3))
            context.restoreGState()
            return
        }
        let layer = selected[0]
        let locked = editor.document.isLocked(layer)
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(accent)
        context.setLineWidth(1.5)
        if locked { context.setLineDash(phase: 0, lengths: [4, 3]) }
        if layer.kind == .arrow || layer.kind == .line {
            if !locked {
                for point in [layer.start, layer.end] { drawHandle(editor.viewPoint(fromOriented: point), round: true, context) }
            }
            return
        }
        let corners = LayerRenderer.corners(of: layer).map { editor.viewPoint(fromOriented: $0) }
        context.addLines(between: corners)
        context.closePath()
        context.strokePath()
        guard !locked else { return }
        context.setLineDash(phase: 0, lengths: [])
        if Self.canRotate(layer.kind), let knob = rotationKnob(layer) {
            let top = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
            context.move(to: top)
            context.addLine(to: knob)
            context.strokePath()
            drawHandle(knob, round: true, context)
        }
        guard layer.kind != .drawing else { return }
        if Self.hasEdgeHandles(layer.kind) {
            for index in 0..<4 {
                let a = corners[index], b = corners[(index + 1) % 4]
                drawHandle(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), round: false, context, size: 7)
            }
        }
        for corner in corners { drawHandle(corner, round: false, context) }
    }

    /// Where the rotation handle sits: above the middle of the top edge, turned with the layer.
    private func rotationKnob(_ layer: PhotoLayer) -> CGPoint? {
        let box = LayerRenderer.bounds(of: layer)
        guard box.width > 0 else { return nil }
        let local = CGPoint(x: box.midX, y: box.minY - 26 / editor.zoom)
        return editor.viewPoint(fromOriented: LayerRenderer.rotate(local, around: CGPoint(x: box.midX, y: box.midY), degrees: layer.rotation))
    }

    private func drawGuides(_ context: CGContext) {
        guard !guides.isEmpty else { return }
        context.saveGState()
        context.setStrokeColor(NSColor.systemPink.cgColor)
        context.setLineWidth(1)
        for guide in guides {
            let point = editor.viewPoint(fromOriented: guide.vertical ? CGPoint(x: guide.value, y: 0) : CGPoint(x: 0, y: guide.value))
            if guide.vertical {
                context.move(to: CGPoint(x: point.x.rounded() + 0.5, y: bounds.minY))
                context.addLine(to: CGPoint(x: point.x.rounded() + 0.5, y: bounds.maxY))
            } else {
                context.move(to: CGPoint(x: bounds.minX, y: point.y.rounded() + 0.5))
                context.addLine(to: CGPoint(x: bounds.maxX, y: point.y.rounded() + 0.5))
            }
        }
        context.strokePath()
        context.restoreGState()
    }

    private func drawMarquee(_ context: CGContext) {
        guard let marquee else { return }
        context.saveGState()
        context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor)
        context.fill(marquee)
        context.setStrokeColor(accent)
        context.setLineWidth(1)
        context.stroke(marquee.insetBy(dx: 0.5, dy: 0.5))
        context.restoreGState()
    }

    enum LabelAnchor { case topLeft, topCenter }

    /// A small dark capsule with white text (the crop's size, "Original").
    private func drawLabel(_ text: String, at point: CGPoint, anchor: LabelAnchor, _ context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let width = size.width + 16, height = size.height + 6
        let origin = anchor == .topLeft ? point : CGPoint(x: point.x - width / 2, y: point.y)
        let rect = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
        context.setFillColor(CGColor(gray: 0, alpha: 0.65))
        context.fillPath()
        context.restoreGState()
        NSGraphicsContext.saveGraphicsState()
        string.draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 3))
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawHandle(_ point: CGPoint, round: Bool, _ context: CGContext, size: CGFloat = 9) {
        let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
        let path = round ? CGPath(ellipseIn: rect, transform: nil) : CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: CGColor(gray: 0, alpha: 0.3))
        context.addPath(path)
        context.setFillColor(.white)
        context.fillPath()
        context.restoreGState()
        context.addPath(path)
        context.setStrokeColor(accent)
        context.setLineWidth(1.5)
        context.strokePath()
    }

    private var cropOnScreen: CGRect { editor.document.cropRect.applying(editor.displayTransform) }

    private func drawCropOverlay(_ context: CGContext) {
        let crop = cropOnScreen
        context.saveGState()
        defer { context.restoreGState() }
        // Dim what's cut away.
        let display = CGRect(origin: .zero, size: editor.displaySize).applying(editor.displayTransform)
        context.addRect(display)
        context.addRect(crop)
        context.setFillColor(CGColor(gray: 0, alpha: 0.58))
        context.fillPath(using: .evenOdd)
        // Thirds.
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.4))
        context.setLineWidth(1)
        for step in 1...2 {
            let x = crop.minX + crop.width * CGFloat(step) / 3, y = crop.minY + crop.height * CGFloat(step) / 3
            context.move(to: CGPoint(x: x, y: crop.minY)); context.addLine(to: CGPoint(x: x, y: crop.maxY))
            context.move(to: CGPoint(x: crop.minX, y: y)); context.addLine(to: CGPoint(x: crop.maxX, y: y))
        }
        context.strokePath()
        context.setStrokeColor(.white)
        context.setLineWidth(1.5)
        context.stroke(crop)
        // Corner brackets, and edge bars when the ratio is free.
        context.setLineWidth(4)
        context.setLineCap(.round)
        let arm = min(22, crop.width / 3, crop.height / 3)
        for (point, dx, dy) in [(CGPoint(x: crop.minX, y: crop.minY), 1.0, 1.0), (CGPoint(x: crop.maxX, y: crop.minY), -1.0, 1.0),
                                (CGPoint(x: crop.maxX, y: crop.maxY), -1.0, -1.0), (CGPoint(x: crop.minX, y: crop.maxY), 1.0, -1.0)] {
            context.move(to: CGPoint(x: point.x + dx * arm, y: point.y))
            context.addLine(to: point)
            context.addLine(to: CGPoint(x: point.x, y: point.y + dy * arm))
        }
        let size = editor.document.cropRect
        drawLabel("\(Int(size.width)) × \(Int(size.height))", at: CGPoint(x: crop.midX, y: crop.maxY + 10), anchor: .topCenter, context)
        if editor.cropAspect == .free {
            let bar = min(14, crop.width / 4, crop.height / 4)
            context.move(to: CGPoint(x: crop.midX - bar, y: crop.minY)); context.addLine(to: CGPoint(x: crop.midX + bar, y: crop.minY))
            context.move(to: CGPoint(x: crop.midX - bar, y: crop.maxY)); context.addLine(to: CGPoint(x: crop.midX + bar, y: crop.maxY))
            context.move(to: CGPoint(x: crop.minX, y: crop.midY - bar)); context.addLine(to: CGPoint(x: crop.minX, y: crop.midY + bar))
            context.move(to: CGPoint(x: crop.maxX, y: crop.midY - bar)); context.addLine(to: CGPoint(x: crop.maxX, y: crop.midY + bar))
        }
        context.strokePath()
    }

    private func drawBrushPreview(_ context: CGContext) {
        guard let hover, editor.tool == .brush || editor.tool == .eraser, !editor.panning else { return }
        let diameter = (editor.tool == .brush ? editor.brushSize : editor.eraserSize) * editor.zoom
        let rect = CGRect(x: hover.x - diameter / 2, y: hover.y - diameter / 2, width: diameter, height: diameter)
        context.saveGState()
        context.setLineWidth(1)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.5))
        context.strokeEllipse(in: rect.insetBy(dx: -1, dy: -1))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        context.strokeEllipse(in: rect)
        context.restoreGState()
    }

    // MARK: Hit testing

    private func viewPoint(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private var tolerance: CGFloat { 6 / editor.zoom }

    /// A handle of the selected layer under `point` (view coordinates).
    private func layerHandle(at point: CGPoint) -> Drag? {
        guard editor.tool != .crop, let layer = editor.selectedLayer, editor.document.isVisible(layer),
              !editor.document.isLocked(layer) else { return nil }
        let near: (CGPoint) -> Bool = { hypot($0.x - point.x, $0.y - point.y) <= 8 }
        if Self.canRotate(layer.kind), let knob = rotationKnob(layer), near(knob) {
            let box = LayerRenderer.bounds(of: layer)
            return .rotate(id: layer.id, center: CGPoint(x: box.midX, y: box.midY))
        }
        let corners = LayerRenderer.corners(of: layer)
        switch layer.kind {
        case .arrow, .line:
            if near(editor.viewPoint(fromOriented: layer.start)) { return .endpoint(id: layer.id, isStart: true) }
            if near(editor.viewPoint(fromOriented: layer.end)) { return .endpoint(id: layer.id, isStart: false) }
        case .drawing:
            return nil
        case .text:
            let box = LayerRenderer.bounds(of: layer)
            for corner in corners where near(editor.viewPoint(fromOriented: corner)) {
                let distance = hypot(corner.x - box.midX, corner.y - box.midY)
                return .scaleText(id: layer.id, startDistance: max(1, distance), startSize: layer.text.size)
            }
        default:
            for (index, corner) in corners.enumerated() where near(editor.viewPoint(fromOriented: corner)) {
                return .resize(id: layer.id, handle: index, start: layer)
            }
            if Self.hasEdgeHandles(layer.kind) {
                for index in 0..<4 {
                    let a = corners[index], b = corners[(index + 1) % 4]
                    if near(editor.viewPoint(fromOriented: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))) {
                        return .resize(id: layer.id, handle: 4 + index, start: layer)
                    }
                }
            }
        }
        return nil
    }

    func cropHandle(at point: CGPoint) -> CropHandle? {
        let crop = cropOnScreen
        let corners = [CGPoint(x: crop.minX, y: crop.minY), CGPoint(x: crop.maxX, y: crop.minY),
                       CGPoint(x: crop.maxX, y: crop.maxY), CGPoint(x: crop.minX, y: crop.maxY)]
        for (index, corner) in corners.enumerated() where hypot(corner.x - point.x, corner.y - point.y) <= 14 {
            return .corner(index)
        }
        if editor.cropAspect == .free {
            if abs(point.y - crop.minY) <= 8, point.x > crop.minX, point.x < crop.maxX { return .edge(0) }
            if abs(point.x - crop.maxX) <= 8, point.y > crop.minY, point.y < crop.maxY { return .edge(1) }
            if abs(point.y - crop.maxY) <= 8, point.x > crop.minX, point.x < crop.maxX { return .edge(2) }
            if abs(point.x - crop.minX) <= 8, point.y > crop.minY, point.y < crop.maxY { return .edge(3) }
        }
        return crop.contains(point) ? .move : nil
    }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        endEditingText()
        window?.makeFirstResponder(self)
        let point = viewPoint(event)
        let oriented = editor.orientedPoint(fromView: point)
        let flags = event.modifierFlags
        downPoint = point
        moved = false
        guides = []
        dragKey = "drag-\(UUID().uuidString)"
        editor.endCoalescing()

        if editor.panning {
            drag = .pan(last: point)
            NSCursor.closedHand.set()
            return
        }
        if event.clickCount == 2, editor.tool != .crop, let hit = editor.layer(at: oriented, tolerance: tolerance), hit.kind == .text {
            beginEditingText(hit.id)
            drag = nil
            return
        }

        switch editor.tool {
        case .crop:
            if let handle = cropHandle(at: point) {
                drag = .crop(handle: handle, start: editor.document.cropRect, origin: oriented)
            } else {
                drag = .pan(last: point)
            }
        case .text:
            if let handle = layerHandle(at: point) {
                drag = handle
            } else if let hit = editor.layer(at: oriented, tolerance: tolerance), hit.kind == .text {
                editor.selection = hit.id
                startMove(at: oriented)
            } else {
                let id = editor.addLayer(editor.newLayer(.text, at: oriented))
                beginEditingText(id, selectAll: true)
                drag = nil
            }
        case .rectangle, .ellipse, .arrow, .line, .redact, .pixelate, .highlight:
            if let handle = layerHandle(at: point) {
                drag = handle
                return
            }
            guard let kind = editor.tool.layerKind else { return }
            var layer = editor.newLayer(kind, at: oriented)
            layer.frame = CGRect(origin: oriented, size: .zero)
            layer.start = oriented
            layer.end = oriented
            let id = editor.addLayer(layer, coalesce: dragKey)
            drag = .create(id: id, origin: oriented)
        case .brush:
            let id: UUID
            // Strokes join the selected drawing, unless it's rotated (its strokes live in its own turned space).
            if let selected = editor.selectedLayer, selected.kind == .drawing, selected.rotation == 0,
               editor.document.isVisible(selected), !editor.document.isLocked(selected) {
                id = selected.id
            } else {
                id = editor.addLayer(PhotoLayer(kind: .drawing), coalesce: dragKey)
            }
            let stroke = Stroke(points: [oriented], width: editor.brushSize, color: editor.brushColor)
            editor.updateLayer(id, coalesce: dragKey) { $0.strokes.append(stroke) }
            drag = .brush(id: id)
        case .eraser:
            let document = editor.document
            var turns: [UUID: (center: CGPoint, degrees: Double)] = [:]
            for layer in document.layers where layer.kind == .drawing && document.isVisible(layer) && !document.isLocked(layer) {
                let box = LayerRenderer.bounds(of: layer)
                turns[layer.id] = (CGPoint(x: box.midX, y: box.midY), layer.rotation)
            }
            editor.update(coalesce: dragKey) { document in
                for index in document.layers.indices {
                    guard let turn = turns[document.layers[index].id] else { continue }
                    let point = LayerRenderer.rotate(oriented, around: turn.center, degrees: -turn.degrees)
                    document.layers[index].strokes.append(Stroke(points: [point], width: editor.eraserSize, color: .black, erase: true))
                }
            }
            drag = .erase(turns: turns)
        case .select, .adjust, .filters, .frame, .layers:
            if !flags.contains(.command), let handle = layerHandle(at: point) {
                drag = handle
            } else if let hit = editor.layer(at: oriented, tolerance: tolerance) {
                // ⌘ picks the layer itself rather than its group; ⇧ adds to (or takes from) the selection.
                let deep = flags.contains(.command)
                if flags.contains(.shift) {
                    editor.select(hit.id, extend: true, wholeGroup: !deep)
                } else if deep || !editor.selectedIDs.contains(hit.id) {
                    editor.select(hit.id, wholeGroup: !deep)
                }
                // Picking a layer from a photo panel shows the layer's own settings.
                if [.adjust, .filters, .frame].contains(editor.tool) { editor.tool = .select }
                guard editor.selectedIDs.contains(hit.id) else {
                    drag = nil
                    return
                }
                // ⌥-drag moves copies, as in other editors.
                if flags.contains(.option) { editor.duplicateSelected(offset: false, coalesce: dragKey) }
                startMove(at: oriented)
            } else {
                let extend = flags.contains(.shift) || flags.contains(.command)
                if !extend { editor.selectedIDs = [] }
                drag = .marquee(origin: point, initial: editor.selectedIDs)
            }
        }
    }

    /// Begins moving the selection from `point` (oriented pixels).
    private func startMove(at point: CGPoint) {
        let movable = editor.selectedLayers.filter { !editor.document.isLocked($0) }
        guard !movable.isEmpty else {
            drag = nil
            return
        }
        drag = .move(start: Dictionary(uniqueKeysWithValues: movable.map { ($0.id, $0) }), origin: point,
                     box: editor.bounds(of: movable))
    }

    /// Pulls a move onto the photo's edges and centre and other layers' edges and centres, when within a
    /// few points. Holding ⌘ moves freely.
    private func snapped(_ delta: CGPoint, box: CGRect, excluding: Set<UUID>) -> CGPoint {
        let threshold = 6 / editor.zoom
        let crop = editor.document.cropRect
        var xs = [crop.minX, crop.midX, crop.maxX], ys = [crop.minY, crop.midY, crop.maxY]
        let document = editor.document
        for layer in document.layers where !excluding.contains(layer.id) && document.isVisible(layer) {
            let other = editor.bounds(of: [layer])
            guard !other.isNull else { continue }
            xs += [other.minX, other.midX, other.maxX]
            ys += [other.minY, other.midY, other.maxY]
        }
        let moved = box.offsetBy(dx: delta.x, dy: delta.y)
        var result = delta
        guides = []
        func best(_ edges: [CGFloat], _ targets: [CGFloat]) -> (CGFloat, CGFloat)? {
            var found: (CGFloat, CGFloat)?
            for edge in edges {
                for target in targets where abs(target - edge) <= threshold && abs(target - edge) < abs(found?.0 ?? .infinity) {
                    found = (target - edge, target)
                }
            }
            return found
        }
        if let (shift, line) = best([moved.minX, moved.midX, moved.maxX], xs) {
            result.x += shift
            guides.append((true, line))
        }
        if let (shift, line) = best([moved.minY, moved.midY, moved.maxY], ys) {
            result.y += shift
            guides.append((false, line))
        }
        return result
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = viewPoint(event)
        let oriented = editor.orientedPoint(fromView: point)
        if hypot(point.x - downPoint.x, point.y - downPoint.y) > 2 { moved = true }
        hover = point
        let shift = event.modifierFlags.contains(.shift)
        guard let drag else { return }
        switch drag {
        case .pan(let last):
            editor.panBy(point.x - last.x, point.y - last.y)
            self.drag = .pan(last: point)
        case .move(let start, let origin, let box):
            guard moved else { return }
            var delta = CGPoint(x: oriented.x - origin.x, y: oriented.y - origin.y)
            // ⇧ keeps to one axis.
            if shift { if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 } }
            if !event.modifierFlags.contains(.command) {
                delta = snapped(delta, box: box, excluding: Set(start.keys))
                if shift { if abs(oriented.x - origin.x) > abs(oriented.y - origin.y) { delta.y = 0 } else { delta.x = 0 } }
            } else {
                guides = []
            }
            editor.update(coalesce: dragKey) { document in
                for index in document.layers.indices {
                    guard var layer = start[document.layers[index].id] else { continue }
                    layer.offset(by: delta)
                    document.layers[index] = layer
                }
            }
        case .resize(let id, let handle, let start):
            let frame = Self.resized(start, handle: handle, to: oriented, keepAspect: shift || (start.kind == .image && handle < 4),
                                     minimum: 4 / editor.zoom)
            editor.updateLayer(id, coalesce: dragKey) { $0.frame = frame }
        case .rotate(let id, let center):
            var angle = atan2(oriented.y - center.y, oriented.x - center.x) * 180 / .pi + 90
            if shift { angle = (angle / 15).rounded() * 15 }
            angle = PhotoLayer.normalized(angle)
            editor.updateLayer(id, coalesce: dragKey) { $0.rotation = angle }
        case .marquee(let origin, let initial):
            let rect = CGRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            marquee = rect
            let a = editor.orientedPoint(fromView: rect.origin), b = editor.orientedPoint(fromView: CGPoint(x: rect.maxX, y: rect.maxY))
            var ids = initial
            for layer in editor.layers(in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)) {
                ids.insert(layer.id)
                if let group = layer.group { ids.formUnion(editor.document.members(of: group).map(\.id)) }
            }
            if ids != editor.selectedIDs { editor.selectedIDs = ids }
            needsDisplay = true
        case .endpoint(let id, let isStart):
            guard let layer = editor.layer(id) else { return }
            let anchor = isStart ? layer.end : layer.start
            let target = shift ? Self.snapped(oriented, from: anchor) : oriented
            editor.updateLayer(id, coalesce: dragKey) { if isStart { $0.start = target } else { $0.end = target } }
        case .scaleText(let id, let startDistance, let startSize):
            guard let layer = editor.layer(id) else { return }
            let distance = hypot(oriented.x - layer.center.x, oriented.y - layer.center.y)
            let size = max(4, (startSize * distance / startDistance).rounded())
            editor.updateLayer(id, coalesce: dragKey) { $0.text.size = size }
        case .create(let id, let origin):
            guard let layer = editor.layer(id) else { return }
            switch layer.kind {
            case .arrow, .line:
                let end = shift ? Self.snapped(oriented, from: origin) : oriented
                editor.updateLayer(id, coalesce: dragKey) { $0.end = end }
            default:
                var width = oriented.x - origin.x, height = oriented.y - origin.y
                if shift {
                    let side = max(abs(width), abs(height))
                    width = side * (width < 0 ? -1 : 1)
                    height = side * (height < 0 ? -1 : 1)
                }
                let rect = CGRect(x: origin.x, y: origin.y, width: width, height: height).standardized
                editor.updateLayer(id, coalesce: dragKey) { $0.frame = rect }
            }
        case .brush(let id):
            guard let layer = editor.layer(id), let last = layer.strokes.last?.points.last,
                  hypot(oriented.x - last.x, oriented.y - last.y) >= 0.75 / editor.zoom else { return }
            editor.updateLayer(id, coalesce: dragKey) { layer in
                layer.strokes[layer.strokes.count - 1].points.append(oriented)
            }
        case .erase(let turns):
            editor.update(coalesce: dragKey) { document in
                for index in document.layers.indices {
                    guard let turn = turns[document.layers[index].id] else { continue }
                    let last = document.layers[index].strokes.count - 1
                    let point = LayerRenderer.rotate(oriented, around: turn.center, degrees: -turn.degrees)
                    if last >= 0 { document.layers[index].strokes[last].points.append(point) }
                }
            }
        case .crop(let handle, let start, let origin):
            let rect = Self.cropped(start, handle: handle, by: CGPoint(x: oriented.x - origin.x, y: oriented.y - origin.y),
                                    bounds: editor.document.orientedBounds, ratio: editor.cropRatio)
            editor.setCrop(rect, coalesce: dragKey)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        defer {
            drag = nil
            guides = []
            marquee = nil
            editor.endCoalescing()
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
        guard let drag else { return }
        switch drag {
        case .create(let id, let origin):
            guard let layer = editor.layer(id) else { return }
            if !moved || LayerRenderer.bounds(of: layer).width * editor.zoom < 3 && LayerRenderer.bounds(of: layer).height * editor.zoom < 3 {
                // A click: a shape of the usual size, centred where you clicked.
                let fresh = editor.newLayer(layer.kind, at: origin)
                editor.updateLayer(id, coalesce: dragKey) {
                    $0.frame = fresh.frame
                    $0.start = fresh.start
                    $0.end = fresh.end
                }
            }
            editor.tool = .select
        case .move(let start, _, _):
            // A click on one layer of a multiple selection (no drag) picks just that layer's group.
            if !moved, !event.modifierFlags.contains(.shift), start.count > 1, editor.selectedGroup == nil,
               let hit = editor.layer(at: editor.orientedPoint(fromView: viewPoint(event)), tolerance: tolerance) {
                editor.select(hit.id)
            }
        case .erase(let turns):
            // Keep the rub-out only in drawings it actually crossed.
            editor.update(coalesce: dragKey) { document in
                for index in document.layers.indices where turns[document.layers[index].id] != nil {
                    var layer = document.layers[index]
                    guard let erase = layer.strokes.last, erase.erase else { continue }
                    layer.strokes.removeLast()
                    let reach = LayerRenderer.bounds(of: layer).insetBy(dx: -erase.width, dy: -erase.width)
                    if erase.points.contains(where: { reach.contains($0) }) { layer.strokes.append(erase) }
                    document.layers[index] = layer
                }
            }
        default:
            break
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        let oriented = editor.orientedPoint(fromView: viewPoint(event))
        guard editor.tool != .crop, let hit = editor.layer(at: oriented, tolerance: tolerance) else { return }
        if !editor.selectedIDs.contains(hit.id) { editor.select(hit.id) }
        let editor = editor
        let several = editor.selectedIDs.count > 1
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Duplicate") { editor.duplicateSelected() })
        menu.addItem(ClosureMenuItem("Copy") { editor.copySelectedLayers() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Bring to Front") { editor.moveSelection(up: true, toEnd: true) })
        menu.addItem(ClosureMenuItem("Bring Forward") { editor.moveSelection(up: true) })
        menu.addItem(ClosureMenuItem("Send Backward") { editor.moveSelection(up: false) })
        menu.addItem(ClosureMenuItem("Send to Back") { editor.moveSelection(up: false, toEnd: true) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Group") { editor.groupSelected() })
        if editor.selectedLayers.contains(where: { $0.group != nil }) {
            menu.addItem(ClosureMenuItem("Ungroup") { editor.ungroupSelected() })
        }
        menu.addItem(ClosureMenuItem(several ? "Merge Layers" : "Merge Down") { editor.mergeSelected() })
        if !several, hit.kind != .image {
            menu.addItem(ClosureMenuItem("Rasterize") { editor.rasterize(hit.id) })
        }
        if !several, hit.kind == .image {
            menu.addItem(ClosureMenuItem("Remove Background") { editor.onRequestBackgroundRemoval(hit.id) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(hit.locked ? "Unlock" : "Lock") { editor.toggleLocked(hit.id) })
        menu.addItem(ClosureMenuItem("Hide") { editor.toggleVisible(hit.id) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Delete") { editor.deleteSelected() })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        hover = viewPoint(event)
        if editor.tool == .brush || editor.tool == .eraser { needsDisplay = true }
        let selecting = [.select, .adjust, .filters, .frame, .layers].contains(editor.tool) && !editor.panning
        let hit = selecting ? editor.layer(at: editor.orientedPoint(fromView: viewPoint(event)), tolerance: tolerance)?.id : nil
        if hit != hoverID {
            hoverID = hit
            needsDisplay = true
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hover = nil
        hoverID = nil
        needsDisplay = true
    }

    public override func scrollWheel(with event: NSEvent) {
        let point = viewPoint(event)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            editor.setZoom(editor.zoom * exp(delta * 0.01), anchor: point)
        } else {
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            editor.panBy(event.scrollingDeltaX * factor, event.scrollingDeltaY * factor)
        }
    }

    public override func magnify(with event: NSEvent) {
        editor.setZoom(editor.zoom * (1 + event.magnification), anchor: viewPoint(event))
    }

    public override func smartMagnify(with event: NSEvent) {
        if abs(editor.zoom - 1) < 0.01 { editor.fit() } else { editor.setZoom(1, anchor: viewPoint(event)) }
    }

    // MARK: Keys

    public override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard modifiers.isSubset(of: [.shift]) else { return super.keyDown(with: event) }
        let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
        let key = event.charactersIgnoringModifiers ?? ""
        switch event.keyCode {
        case 49:
            if !event.isARepeat {
                editor.panning = true
                window?.invalidateCursorRects(for: self)
            }
        case 42:
            // Hold \ to see the photo without its adjustments and filter.
            if !event.isARepeat, editor.tool != .crop { editor.comparing = true }
        case 48:
            editor.panelsHidden.toggle()
        case 51, 117:
            editor.deleteSelected()
        case 123: editor.nudge(-step, 0)
        case 124: editor.nudge(step, 0)
        case 125: editor.nudge(0, step)
        case 126: editor.nudge(0, -step)
        case 36, 76:
            if editor.tool == .crop {
                editor.tool = .select
            } else if let layer = editor.selectedLayer, layer.kind == .text {
                beginEditingText(layer.id)
            }
        case 53:
            if editor.tool == .crop {
                editor.cancelCrop()
            } else if !editor.selectedIDs.isEmpty {
                editor.selectedIDs = []
            } else if editor.tool != .select {
                editor.tool = .select
            }
        case 33, 30:
            // [ and ] change the brush or eraser size.
            let factor = event.keyCode == 30 ? 1.2 : 1 / 1.2
            if editor.tool == .eraser {
                editor.eraserSize = min(2000, max(2, (editor.eraserSize * factor).rounded()))
            } else {
                editor.brushSize = min(1000, max(1, (editor.brushSize * factor).rounded()))
            }
            needsDisplay = true
        default:
            if modifiers.isEmpty, let digit = Int(key), !editor.selectedIDs.isEmpty {
                // 1…9 set the selection's opacity to 10…90%, 0 to 100%.
                editor.updateSelected(coalesce: "opacityKey") { $0.opacity = digit == 0 ? 1 : Double(digit) / 10 }
            } else if modifiers.isEmpty, let tool = PhotoTool.allCases.first(where: { $0.key == key.lowercased() }) {
                editor.tool = tool
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// Space (pan) and \\ (compare) end with their key, which never comes if focus moves away first.
    private func releaseHeldKeys() {
        if editor.panning { editor.panning = false }
        if editor.comparing { editor.comparing = false }
        window?.invalidateCursorRects(for: self)
    }

    public override func resignFirstResponder() -> Bool {
        releaseHeldKeys()
        return super.resignFirstResponder()
    }

    private var keyObserver: NSObjectProtocol?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseHeldKeys() }
        }
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            editor.panning = false
            window?.invalidateCursorRects(for: self)
        } else if event.keyCode == 42 {
            editor.comparing = false
        } else {
            super.keyUp(with: event)
        }
    }

    public override func resetCursorRects() {
        let cursor: NSCursor
        if editor.panning {
            cursor = .openHand
        } else {
            switch editor.tool {
            case .text: cursor = .iBeam
            case .rectangle, .ellipse, .arrow, .line, .redact, .pixelate, .highlight, .brush, .eraser: cursor = .crosshair
            default: cursor = .arrow
            }
        }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Typing on the photo

    /// Puts a text view exactly over a text layer, in its font, size, colour and alignment.
    public func beginEditingText(_ id: UUID, selectAll: Bool = false) {
        guard let layer = editor.document.layers.first(where: { $0.id == id }), layer.kind == .text, !layer.locked else { return }
        endEditingText()
        editor.selection = id
        if editor.tool != .select { editor.tool = .select }
        let view = InlineTextView(frame: .zero)
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        // The field's width is set from the layer, so alignment works inside it.
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.focusRingType = .none
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude)
        view.string = layer.text.content
        view.delegate = self
        // Only ends this session: an old text view finishing late mustn't end a newer one.
        view.onEnd = { [weak self, weak view] in
            guard let self, let view, self.inlineText === view else { return }
            self.endEditingText()
        }
        view.setAccessibilityLabel("Text")
        addSubview(view)
        inlineText = view
        editingTextID = id
        inlineStyleKey = nil
        layoutInlineText()
        window?.makeFirstResponder(view)
        if selectAll {
            view.selectAll(nil)
        } else {
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        }
        needsDisplay = true
    }

    /// Finishes typing; text left empty removes its layer.
    public func endEditingText() {
        guard let view = inlineText, let id = editingTextID else { return }
        inlineText = nil
        editingTextID = nil
        let text = view.string
        let hadFocus = window?.firstResponder === view
        view.removeFromSuperview()
        editor.endCoalescing()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { editor.deleteLayer(id) }
        if hadFocus { window?.makeFirstResponder(self) }
        needsDisplay = true
    }

    public func textDidChange(_ notification: Notification) {
        guard let view = inlineText, let id = editingTextID else { return }
        let text = view.string
        editor.updateLayer(id, coalesce: "inline.\(id)") { $0.text.content = text }
        layoutInlineText()
    }

    /// Keeps the text view on its layer as the view zooms and pans, and stops when the layer goes.
    private func syncInlineText() {
        guard let id = editingTextID else { return }
        guard editor.selection == id, editor.tool == .select, editor.document.layers.contains(where: { $0.id == id }) else {
            return endEditingText()
        }
        layoutInlineText()
    }

    private func layoutInlineText() {
        guard let view = inlineText, let id = editingTextID,
              let layer = editor.document.layers.first(where: { $0.id == id }) else { return }
        let style = layer.text
        let zoom = editor.zoom
        let key = "\(style.font)\(style.weight)\(style.size)\(style.italic)\(style.align)\(style.color)\(zoom)"
        if key != inlineStyleKey {
            inlineStyleKey = key
            var scaled = style
            scaled.size = style.size * zoom
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = style.align == .left ? .left : style.align == .center ? .center : .right
            let color = NSColor(cgColor: style.color.cgColor) ?? .white
            let attributes: [NSAttributedString.Key: Any] = [.font: LayerRenderer.font(scaled) as NSFont, .foregroundColor: color,
                                                             .paragraphStyle: paragraph]
            view.typingAttributes = attributes
            if let storage = view.textStorage, view.markedRange().length == 0 {
                storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            }
            view.insertionPointColor = color
        }
        let box = LayerRenderer.bounds(of: layer)
        let padding = LayerRenderer.textPadding(style)
        let inner = box.insetBy(dx: padding.width, dy: padding.height)
        let origin = editor.viewPoint(fromOriented: inner.origin)
        let size = CGSize(width: inner.width * zoom, height: inner.height * zoom)
        // Room for the next letter, on the side the text grows towards.
        let slack = style.size * zoom
        let x = switch style.align {
        case .left: origin.x
        case .center: origin.x - slack / 2
        case .right: origin.x - slack
        }
        view.frame = CGRect(x: x, y: origin.y, width: size.width + slack, height: size.height + 2)
    }

    // MARK: Drop

    private func imageURLs(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        imageURLs(sender).isEmpty ? [] : .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = imageURLs(sender)
        guard !urls.isEmpty else { return false }
        onDropFiles(urls)
        return true
    }

    // MARK: Geometry helpers

    /// Snaps `point` to the nearest 45° line through `anchor`.
    static func snapped(_ point: CGPoint, from anchor: CGPoint) -> CGPoint {
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        let length = hypot(dx, dy)
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: anchor.x + cos(angle) * length, y: anchor.y + sin(angle) * length)
    }

    /// A box layer's frame after dragging `handle` to `point`, the opposite corner (or edge) staying put.
    /// Handles 0–3 are the corners from the top left, 4–7 the middles of the top, right, bottom and left edges.
    static func resized(_ layer: PhotoLayer, handle: Int, to point: CGPoint, keepAspect: Bool, minimum: CGFloat) -> CGRect {
        let box = LayerRenderer.bounds(of: layer)
        let center = CGPoint(x: box.midX, y: box.midY)
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                       CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        let edges = [CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.maxX, y: box.midY),
                     CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.minX, y: box.midY)]
        let isEdge = handle >= 4
        let handleLocal = isEdge ? edges[handle - 4] : corners[handle]
        let oppositeLocal = isEdge ? edges[(handle - 4 + 2) % 4] : corners[(handle + 2) % 4]
        let opposite = LayerRenderer.rotate(oppositeLocal, around: center, degrees: layer.rotation)
        // The drag in the layer's own unrotated axes.
        let vector = LayerRenderer.rotate(CGPoint(x: point.x - opposite.x, y: point.y - opposite.y), around: .zero, degrees: -layer.rotation)
        let sx: CGFloat = handleLocal.x >= oppositeLocal.x ? 1 : -1, sy: CGFloat = handleLocal.y >= oppositeLocal.y ? 1 : -1
        var width = max(minimum, vector.x * sx), height = max(minimum, vector.y * sy)
        var offset: CGPoint
        if isEdge {
            let horizontal = handle == 5 || handle == 7
            if horizontal { height = box.height } else { width = box.width }
            offset = horizontal ? CGPoint(x: sx * width / 2, y: 0) : CGPoint(x: 0, y: sy * height / 2)
        } else {
            if keepAspect, box.width > 0, box.height > 0 {
                let ratio = box.width / box.height
                if width / height > ratio { height = width / ratio } else { width = height * ratio }
            }
            offset = CGPoint(x: sx * width / 2, y: sy * height / 2)
        }
        offset = LayerRenderer.rotate(offset, around: .zero, degrees: layer.rotation)
        let newCenter = CGPoint(x: opposite.x + offset.x, y: opposite.y + offset.y)
        return CGRect(x: newCenter.x - width / 2, y: newCenter.y - height / 2, width: width, height: height)
    }

    /// The crop after dragging `handle` by `delta`, kept inside `bounds`, at least 16 px, and at `ratio`.
    static func cropped(_ start: CGRect, handle: CropHandle, by delta: CGPoint, bounds: CGRect, ratio: CGFloat?) -> CGRect {
        let minimum: CGFloat = 16
        switch handle {
        case .move:
            let x = min(max(start.minX + delta.x, bounds.minX), bounds.maxX - start.width)
            let y = min(max(start.minY + delta.y, bounds.minY), bounds.maxY - start.height)
            return CGRect(x: x, y: y, width: start.width, height: start.height)
        case .edge(let edge):
            var rect = start
            switch edge {
            case 0:
                let top = min(max(start.minY + delta.y, bounds.minY), start.maxY - minimum)
                rect = CGRect(x: start.minX, y: top, width: start.width, height: start.maxY - top)
            case 1:
                let right = max(min(start.maxX + delta.x, bounds.maxX), start.minX + minimum)
                rect.size.width = right - start.minX
            case 2:
                let bottom = max(min(start.maxY + delta.y, bounds.maxY), start.minY + minimum)
                rect.size.height = bottom - start.minY
            default:
                let left = min(max(start.minX + delta.x, bounds.minX), start.maxX - minimum)
                rect = CGRect(x: left, y: start.minY, width: start.maxX - left, height: start.height)
            }
            return rect
        case .corner(let index):
            let corners = [CGPoint(x: start.minX, y: start.minY), CGPoint(x: start.maxX, y: start.minY),
                           CGPoint(x: start.maxX, y: start.maxY), CGPoint(x: start.minX, y: start.maxY)]
            let fixed = corners[(index + 2) % 4], moving = corners[index]
            let sx: CGFloat = moving.x > fixed.x ? 1 : -1, sy: CGFloat = moving.y > fixed.y ? 1 : -1
            var width = max(minimum, (moving.x + delta.x - fixed.x) * sx)
            var height = max(minimum, (moving.y + delta.y - fixed.y) * sy)
            if let ratio {
                if width / height > ratio { height = width / ratio } else { width = height * ratio }
            }
            let maxWidth = sx > 0 ? bounds.maxX - fixed.x : fixed.x - bounds.minX
            let maxHeight = sy > 0 ? bounds.maxY - fixed.y : fixed.y - bounds.minY
            if ratio != nil {
                let scale = min(1, maxWidth / width, maxHeight / height)
                width *= scale
                height *= scale
            } else {
                width = min(width, maxWidth)
                height = min(height, maxHeight)
            }
            let x = sx > 0 ? fixed.x : fixed.x - width
            let y = sy > 0 ? fixed.y : fixed.y - height
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Created in code") }

    @objc private func run() { handler() }
}

/// The text view used for typing on the photo: Esc or ⌘↩ finishes, and so does clicking elsewhere.
final class InlineTextView: NSTextView {
    var onEnd: () -> Void = {}

    override func cancelOperation(_ sender: Any?) { onEnd() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command) {
            onEnd()
        } else {
            super.keyDown(with: event)
        }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { DispatchQueue.main.async { [weak self] in self?.onEnd() } }
        return resigned
    }
}

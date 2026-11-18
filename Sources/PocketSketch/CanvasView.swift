import AppKit
import UniformTypeIdentifiers

/// The native drawing surface: input, camera, rendering, selection chrome and text editing.
public final class SketchCanvasView: NSView, NSTextViewDelegate {
    public let editor: SketchEditor
    public let renderer: SketchRenderer
    public let store: SketchStore

    /// Shows the keyboard shortcuts (the host decides how).
    public var showHelp: () -> Void = {}
    /// Shows find (⌘F).
    public var showFind: () -> Void = {}

    private enum Session {
        case translate(TranslateSession)
        case resize(ResizeSession)
        case rotate(RotateSession)
        case brush(BrushSession)
        case freehand(FreehandSession)
        case erase(EraseSession)
        case create(CreateSession)
        case arrow(ArrowSession)
        case bend(BendSession)
        case pan(start: CGPoint, camera: (x: CGFloat, y: CGFloat, zoom: CGFloat))
        /// Pressed on a shape; becomes a translate after a small drag.
        case pending(start: CGPoint, page: CGPoint, hitID: String, wasSelected: Bool, duplicate: Bool)
    }

    private var session: Session?
    private var lastEvent: NSEvent?
    private var hoverID: String?
    private var spaceHeld = false
    private var textView: CanvasTextView?
    private var textUndo = UndoManager()
    private var imageCache: [String: CGImage] = [:]

    public init(editor: SketchEditor, store: SketchStore) {
        self.editor = editor
        self.store = store
        self.renderer = SketchRenderer(theme: .light)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.image.identifier)])
        renderer.image = { [weak self] id in self?.image(for: id) }
        editor.changed = { [weak self] in
            self?.syncTheme()
            self?.needsDisplay = true
            self?.layoutTextView()
            self?.syncTextEditing()
        }
        syncTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }
    public override var undoManager: UndoManager? { editor.undoManager }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncTheme()
        needsDisplay = true
    }

    /// The system's light/dark mode (not the window's, which follows the page background).
    private var systemIsDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// The current page's theme: its own background, or the system's light/dark mode.
    public var theme: SketchTheme {
        SketchTheme.forPage(editor.page, systemDark: systemIsDark)
    }

    /// Applies the page's theme to drawing, text measuring and the window's chrome.
    /// Called before every draw and before exports and copies.
    public func syncTheme() {
        let current = theme
        if renderer.theme != current {
            renderer.theme = current
            editor.theme = current
        }
        // Toolbars match the page: a dark page gets dark chrome even in light mode.
        let appearance: NSAppearance? = current.customBackground == nil ? nil : NSAppearance(named: current.isDark ? .darkAqua : .aqua)
        if let window, window.appearance?.name != appearance?.name {
            window.appearance = appearance
        }
    }

    private func image(for id: String) -> CGImage? {
        if let cached = imageCache[id] { return cached }
        guard let asset = editor.document.assets[id],
              let source = CGImageSourceCreateWithURL(store.url(for: asset) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        imageCache[id] = image
        return image
    }

    private var zoom: CGFloat { editor.camera.zoom }

    private func pagePoint(_ event: NSEvent) -> CGPoint {
        editor.screenToPage(convert(event.locationInWindow, from: nil))
    }

    private func screenRect(_ pageRect: CGRect) -> CGRect {
        let a = editor.pageToScreen(pageRect.origin)
        return CGRect(x: a.x, y: a.y, width: pageRect.width * zoom, height: pageRect.height * zoom)
    }

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        syncTheme()
        let theme = renderer.theme
        context.setFillColor(theme.background)
        context.fill(dirtyRect)
        if editor.showGrid { drawGrid(context, dirtyRect) }

        let camera = editor.camera
        context.saveGState()
        context.scaleBy(x: camera.zoom, y: camera.zoom)
        context.translateBy(x: camera.x, y: camera.y)
        var options = SketchRenderer.Options()
        let topLeft = editor.screenToPage(dirtyRect.origin)
        options.visible = CGRect(x: topLeft.x, y: topLeft.y, width: dirtyRect.width / camera.zoom, height: dirtyRect.height / camera.zoom)
        options.editingID = editor.editingTextID
        if case .erase(let erase) = session { options.dimmed = erase.pending }
        renderer.draw(editor.shapes, in: context, lookup: editor.lookup, options: options)
        if case .freehand(let stroke) = session {
            renderer.drawLiveStroke(stroke.shape, in: context)
        }
        context.restoreGState()
        drawOverlays(context)
    }

    /// Dot grid in screen space; coarser levels appear as you zoom out.
    private func drawGrid(_ context: CGContext, _ dirty: CGRect) {
        var step = editor.gridSize * zoom
        while step < 12 { step *= 5 }
        let camera = editor.camera
        let offsetX = (camera.x * zoom).truncatingRemainder(dividingBy: step)
        let offsetY = (camera.y * zoom).truncatingRemainder(dividingBy: step)
        context.setFillColor(renderer.theme.gridDot.copy(alpha: 0.55)!)
        var x = floor((dirty.minX - offsetX) / step) * step + offsetX
        while x <= dirty.maxX {
            var y = floor((dirty.minY - offsetY) / step) * step + offsetY
            while y <= dirty.maxY {
                context.fillEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                y += step
            }
            x += step
        }
    }

    private func drawOverlays(_ context: CGContext) {
        let theme = renderer.theme
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Hover outline.
        if editor.tool == .select, session == nil, let id = hoverID, !editor.selection.contains(id), let shape = editor.shape(id) {
            strokeOutline(of: shape, context, color: theme.selection, width: 1.5)
        }
        // Arrow target highlight.
        if case .arrow(let arrow) = session, let id = arrow.targetID, let target = editor.shape(id) {
            strokeOutline(of: target, context, color: theme.selection, width: 2.5)
        }
        // Eraser trail.
        if case .erase(let erase) = session, erase.trail.count > 1 {
            context.setStrokeColor(CGColor(gray: 0.5, alpha: 0.35))
            context.setLineWidth(10)
            context.addLines(between: erase.trail.map { editor.pageToScreen($0) })
            context.strokePath()
        }
        // Marquee.
        if case .brush(let brush) = session {
            let rect = screenRect(brush.rect)
            context.setFillColor(theme.brushFill)
            context.fill(rect)
            context.setStrokeColor(theme.brushStroke)
            context.setLineWidth(1)
            context.stroke(rect)
        }
        // Snap guides.
        if case .translate(let translate) = session, !translate.guides.isEmpty {
            context.setStrokeColor(theme.snapLine)
            context.setLineWidth(1)
            for guide in translate.guides {
                context.move(to: editor.pageToScreen(guide.from))
                context.addLine(to: editor.pageToScreen(guide.to))
            }
            context.strokePath()
        }
        drawSelection(context)
    }

    private func strokeOutline(of shape: Shape, _ context: CGContext, color: CGColor, width: CGFloat) {
        let points: [CGPoint]
        let closed: Bool
        if shape.kind == .arrow {
            points = Arrows.layout(shape, shapes: editor.lookup).polyline
            closed = false
        } else if shape.isFreehand {
            points = ShapeGeometry.pageOutline(shape)
            closed = false
        } else {
            points = ShapeGeometry.pageOutline(shape)
            closed = true
        }
        guard points.count > 1 else { return }
        context.addLines(between: points.map { editor.pageToScreen($0) })
        if closed { context.closePath() }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.strokePath()
    }

    private func drawSelection(_ context: CGContext) {
        guard editor.tool == .select, !editor.selection.isEmpty, editor.editingTextID == nil else { return }
        let theme = renderer.theme
        let selected = editor.selectedShapes
        if selected.count > 1 {
            for shape in selected { strokeOutline(of: shape, context, color: theme.selection.copy(alpha: 0.5)!, width: 1) }
        }
        if selected.count == 1, let arrow = selected.first, arrow.kind == .arrow {
            strokeOutline(of: arrow, context, color: theme.selection.copy(alpha: 0.6)!, width: 1)
            for (_, point) in arrowHandles(arrow) { drawHandle(editor.pageToScreen(point), context, round: true) }
            return
        }
        guard let box = editor.selectionBox else { return }
        let corners = [box.point(0, 0), box.point(1, 0), box.point(1, 1), box.point(0, 1)].map { editor.pageToScreen($0) }
        context.addLines(between: corners)
        context.closePath()
        context.setStrokeColor(theme.selection)
        context.setLineWidth(1.5)
        context.strokePath()
        if selected.contains(where: \.isLocked) { return }
        let small = box.size.width * zoom < 16 && box.size.height * zoom < 16
        for (index, corner) in corners.enumerated() where !small || index == 2 {
            drawHandle(corner, context, round: false)
        }
    }

    private func drawHandle(_ point: CGPoint, _ context: CGContext, round: Bool) {
        let rect = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
        let path = round ? CGPath(ellipseIn: rect.insetBy(dx: -1, dy: -1), transform: nil) : CGPath(rect: rect, transform: nil)
        context.addPath(path)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(renderer.theme.selection)
        context.setLineWidth(1.5)
        context.strokePath()
    }

    private func arrowHandles(_ arrow: Shape) -> [(Handle, CGPoint)] {
        let layout = Arrows.layout(arrow, shapes: editor.lookup)
        var handles: [(Handle, CGPoint)] = [(.arrowStart, layout.start), (.arrowEnd, layout.end)]
        if arrow.elbow != true { handles.append((.arrowBend, layout.middle)) }
        return handles
    }

    // MARK: Handle hit-testing (screen space)

    private func handle(at screen: CGPoint) -> Handle? {
        guard editor.tool == .select, editor.editingTextID == nil, !editor.selection.isEmpty else { return nil }
        let selected = editor.selectedShapes
        if selected.contains(where: \.isLocked) { return nil }
        if selected.count == 1, let arrow = selected.first, arrow.kind == .arrow {
            for (handle, point) in arrowHandles(arrow) where editor.pageToScreen(point).distance(to: screen) <= 9 {
                return handle
            }
            return nil
        }
        guard let box = editor.selectionBox else { return nil }
        let tooSmallForSides = box.size.width * zoom < 32 || box.size.height * zoom < 32
        for handle in Handle.resizeHandles {
            if !handle.isCorner && tooSmallForSides { continue }
            let (u, v) = handle.position!
            let target = editor.pageToScreen(box.point(u, v))
            if handle.isCorner {
                if target.distance(to: screen) <= 9 { return handle }
            } else {
                // Sides: anywhere along the edge, within the hit distance.
                let (a, b): (CGPoint, CGPoint) = u == 0.5
                    ? (editor.pageToScreen(box.point(0, v)), editor.pageToScreen(box.point(1, v)))
                    : (editor.pageToScreen(box.point(u, 0)), editor.pageToScreen(box.point(u, 1)))
                if Geometry.distance(screen, toSegment: a, b) <= 5 { return handle }
            }
        }
        // Rotation zones just outside each corner.
        for (u, v) in [(CGFloat(0), CGFloat(0)), (1, 0), (1, 1), (0, 1)] {
            let corner = editor.pageToScreen(box.point(u, v))
            let outward = (editor.pageToScreen(box.point(u, v)) - editor.pageToScreen(box.point(0.5, 0.5))).normalized
            if (corner + outward * 14).distance(to: screen) <= 11 { return .rotate }
        }
        return nil
    }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishTextEditing()
        lastEvent = event
        let screen = convert(event.locationInWindow, from: nil)
        let page = editor.screenToPage(screen)
        let flags = event.modifierFlags

        if spaceHeld || editor.tool == .hand {
            session = .pan(start: screen, camera: editor.camera)
            NSCursor.closedHand.set()
            return
        }
        if event.clickCount == 2, editor.tool == .select || editor.tool == .text {
            doubleClick(at: page)
            return
        }

        switch editor.tool {
        case .select:
            if let handle = handle(at: screen) {
                startHandleDrag(handle, at: page)
                return
            }
            if let hit = editor.hitTest(page, zoom: zoom) {
                let ids = editor.expandGroups([hit.id])
                let wasSelected = editor.selection.contains(hit.id)
                if flags.contains(.shift) {
                    if wasSelected {
                        editor.setSelection(editor.selection.filter { !ids.contains($0) })
                        return
                    }
                    editor.setSelection(editor.selection + ids)
                } else if !wasSelected {
                    editor.setSelection(ids)
                }
                session = .pending(start: screen, page: page, hitID: hit.id, wasSelected: wasSelected, duplicate: flags.contains(.option))
            } else {
                if !flags.contains(.shift) { editor.setSelection([]) }
                session = .brush(BrushSession(editor: editor, start: page, additive: flags.contains(.shift)))
            }
        case .draw, .highlight:
            let isPen = event.subtype == .tabletPoint
            NSEvent.isMouseCoalescingEnabled = false
            session = .freehand(FreehandSession(editor: editor, kind: editor.tool == .draw ? .draw : .highlight,
                                                start: page, pressure: isPen ? CGFloat(event.pressure) : nil, isPen: isPen))
        case .eraser:
            session = .erase(EraseSession(editor: editor, start: page, mode: editor.eraserMode))
        case .rectangle, .ellipse, .diamond, .triangle, .note, .text:
            if editor.tool == .text, let hit = editor.hitTest(page, zoom: zoom), hit.kind == .text {
                beginTextEditing(hit.id)
                return
            }
            session = .create(CreateSession(editor: editor, kind: editor.tool.shapeKind!, start: page))
        case .arrow, .line:
            session = .arrow(ArrowSession(editor: editor, start: page, zoom: zoom, line: editor.tool == .line,
                                          noBinding: flags.contains(.command), exact: flags.contains(.option)))
        case .hand:
            break
        }
        needsDisplay = true
    }

    private func startHandleDrag(_ handle: Handle, at page: CGPoint) {
        guard let box = editor.selectionBox else { return }
        switch handle {
        case .rotate:
            session = .rotate(RotateSession(editor: editor, start: page, box: box))
        case .arrowStart, .arrowEnd:
            session = .arrow(ArrowSession(editor: editor, arrowID: editor.selection[0], end: handle))
        case .arrowBend:
            session = .bend(BendSession(editor: editor, arrowID: editor.selection[0]))
        default:
            session = .resize(ResizeSession(editor: editor, handle: handle, box: box))
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        lastEvent = event
        update(with: event)
    }

    /// Feeds the current pointer and modifiers into the active session.
    private func update(with event: NSEvent) {
        let screen = convert(event.locationInWindow, from: nil)
        let page = editor.screenToPage(screen)
        let flags = event.modifierFlags
        switch session {
        case .pan(let start, let camera):
            let d = screen - start
            editor.setCamera(x: camera.x + d.x / camera.zoom, y: camera.y + d.y / camera.zoom, zoom: camera.zoom)
        case .pending(let start, _, _, _, let duplicate):
            guard start.distance(to: screen) > 4 else { return }
            if case .pending(_, let origin, _, _, _) = session {
                let translate = TranslateSession(editor: editor, start: origin, duplicate: duplicate)
                session = .translate(translate)
                translate.update(page, zoom: zoom, axisLock: flags.contains(.shift), snap: !flags.contains(.command))
            }
        case .translate(let s):
            s.update(page, zoom: zoom, axisLock: flags.contains(.shift), snap: !flags.contains(.command))
        case .resize(let s):
            s.update(page, keepAspect: flags.contains(.shift), fromCentre: flags.contains(.option))
        case .rotate(let s):
            s.update(page, snap: flags.contains(.shift))
        case .brush(let s):
            s.update(page, contain: flags.contains(.command))
        case .freehand(let s):
            let before = s.bounds
            s.add(page, pressure: event.subtype == .tabletPoint ? CGFloat(event.pressure) : nil)
            // Redraw only around the stroke.
            let width = max(Self.liveStrokePadding(s.shape), 4)
            setNeedsDisplay(screenRect(before.union(s.bounds).insetBy(dx: -width, dy: -width)))
            return
        case .erase(let s):
            s.update(page, zoom: zoom)
            needsDisplay = true
        case .create(let s):
            s.update(page, square: flags.contains(.shift), fromCentre: flags.contains(.option))
        case .arrow(let s):
            s.update(page, zoom: zoom, noBinding: flags.contains(.command), exact: flags.contains(.option))
        case .bend(let s):
            s.update(page, zoom: zoom)
        case nil:
            break
        }
        needsDisplay = true
    }

    private static func liveStrokePadding(_ shape: Shape) -> CGFloat {
        shape.kind == .highlight ? SketchRenderer.highlightWidth(shape) : shape.strokeWidth * 3 + 4
    }

    public override func mouseUp(with event: NSEvent) {
        lastEvent = nil
        NSEvent.isMouseCoalescingEnabled = true
        let current = session
        session = nil
        switch current {
        case .pending(_, _, let hitID, let wasSelected, _):
            // A click on an already-selected shape in a multi-selection selects just that shape.
            if wasSelected, !event.modifierFlags.contains(.shift), editor.selection.count > 1 {
                editor.setSelection(editor.expandGroups([hitID]))
            }
        case .translate(let s): s.end()
        case .resize(let s): s.end()
        case .rotate(let s): s.end()
        case .freehand(let s):
            s.end(zoom: zoom)
        case .erase(let s): s.end()
        case .create(let s):
            let id = s.end(zoom: zoom)
            if editor.tool == .text || editor.tool == .note {
                editor.didCreateWithCurrentTool()
                beginTextEditing(id)
            } else {
                editor.didCreateWithCurrentTool()
            }
        case .arrow(let s):
            s.end()
            if editor.shape(s.id) != nil { editor.didCreateWithCurrentTool() }
        case .bend(let s): s.end()
        case .brush, .pan, nil: break
        }
        updateCursor(at: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    public override func otherMouseDown(with event: NSEvent) {
        session = .pan(start: convert(event.locationInWindow, from: nil), camera: editor.camera)
        NSCursor.closedHand.set()
    }

    public override func otherMouseDragged(with event: NSEvent) { update(with: event) }
    public override func otherMouseUp(with event: NSEvent) { session = nil; NSCursor.arrow.set() }

    public override func flagsChanged(with event: NSEvent) {
        // Re-run the gesture so ⇧/⌥/⌘ take effect without moving the mouse.
        if let last = lastEvent, session != nil,
           let replay = NSEvent.mouseEvent(with: last.type, location: last.locationInWindow, modifierFlags: event.modifierFlags,
                                           timestamp: event.timestamp, windowNumber: last.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: last.pressure) {
            if case .freehand = session { return }
            update(with: replay)
        }
    }

    // MARK: Double-click

    private func doubleClick(at page: CGPoint) {
        if let hit = editor.hitTest(page, zoom: zoom) {
            if let group = hit.groupID, editor.enteredGroupID != group {
                editor.enterGroup(of: hit.id)
                editor.setSelection([hit.id])
                return
            }
            if hit.kind == .text || hit.hasLabel {
                beginTextEditing(hit.id)
                return
            }
            if hit.kind == .arrow { return }
        }
        // Double-click empty canvas: new text.
        let text = editor.newShape(.text, at: CGPoint(x: page.x - 4, y: page.y - 16), size: CGSize(width: 10, height: 10))
        editor.add([text], name: "Add Text")
        beginTextEditing(text.id)
    }

    // MARK: Hover and cursor

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    public override func mouseMoved(with event: NSEvent) {
        let screen = convert(event.locationInWindow, from: nil)
        if editor.tool == .select {
            let hit = editor.hitTest(editor.screenToPage(screen), zoom: zoom)?.id
            if hit != hoverID {
                hoverID = hit
                needsDisplay = true
            }
        }
        updateCursor(at: screen)
    }

    public override func mouseExited(with event: NSEvent) {
        if hoverID != nil { hoverID = nil; needsDisplay = true }
    }

    private func updateCursor(at screen: CGPoint) {
        if spaceHeld || editor.tool == .hand { return NSCursor.openHand.set() }
        switch editor.tool {
        case .select:
            if let handle = handle(at: screen) { return cursor(for: handle).set() }
            NSCursor.arrow.set()
        case .text:
            NSCursor.iBeam.set()
        case .eraser:
            Self.eraserCursor.set()
        default:
            NSCursor.crosshair.set()
        }
    }

    private func cursor(for handle: Handle) -> NSCursor {
        if handle == .rotate { return Self.rotateCursor }
        if [.arrowStart, .arrowEnd, .arrowBend].contains(handle) { return .pointingHand }
        let position: NSCursor.FrameResizePosition = switch handle {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        default: .bottomRight
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    private static let rotateCursor: NSCursor = symbolCursor("arrow.trianglehead.clockwise.rotate.90")
    private static let eraserCursor: NSCursor = symbolCursor("circle")

    private static func symbolCursor(_ name: String) -> NSCursor {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return .crosshair }
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            symbol.draw(in: rect.insetBy(dx: 3, dy: 3))
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 11, y: 11))
    }

    // MARK: Trackpad and wheel

    public override func scrollWheel(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        let location = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas && flags.isEmpty {
            // Two-finger scroll pans (momentum arrives as more events).
            editor.pan(by: CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY))
            return
        }
        // Mouse wheel, or ⌘/⌃/⌥ + scroll: zoom around the pointer.
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 4
        let change = min(10, max(-10, delta)) / 100
        editor.zoom(to: zoom * (1 + change), around: location)
    }

    public override func magnify(with event: NSEvent) {
        editor.zoom(to: zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    public override func smartMagnify(with event: NSEvent) {
        if abs(zoom - 1) < 0.01 {
            editor.zoomToFit(viewSize: bounds.size)
        } else {
            editor.zoom(to: 1, around: convert(event.locationInWindow, from: nil))
        }
    }

    // MARK: Keyboard

    public override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if key == " " {
            if !spaceHeld {
                spaceHeld = true
                NSCursor.openHand.set()
            }
            return
        }
        if flags.isEmpty || flags == .shift {
            if let tool = Self.toolShortcuts[key], flags.isEmpty {
                editor.tool = tool
                updateCursor(at: convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
                return
            }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            switch event.keyCode {
            case 51, 117: editor.deleteSelection(); return                      // delete, forward delete
            case 123: editor.nudge(-step, 0); return                           // ←
            case 124: editor.nudge(step, 0); return                            // →
            case 125: editor.nudge(0, step); return                            // ↓
            case 126: editor.nudge(0, -step); return                           // ↑
            case 53:                                                            // escape
                if session != nil { cancelSession() } else if editor.enteredGroupID != nil { editor.setSelection([]) } else { editor.setSelection([]) }
                return
            case 36, 76:                                                        // return: edit the selected shape's text
                if editor.selection.count == 1, let shape = editor.selectedShapes.first, shape.kind == .text || shape.hasLabel {
                    beginTextEditing(shape.id)
                }
                return
            default: break
            }
            switch key {
            case "q": editor.toolLocked.toggle(); return
            case "]": editor.reorder(.forward); return
            case "[": editor.reorder(.backward); return
            case "?", "/": showHelp(); return
            case "!" where flags == .shift, "1" where flags == .shift: editor.zoomToFit(viewSize: bounds.size); return
            case "@" where flags == .shift, "2" where flags == .shift: editor.zoomToSelection(viewSize: bounds.size); return
            default: break
            }
            // Swallow other plain keys so the system doesn't beep.
            if flags.isEmpty, !key.isEmpty { return }
        }
        super.keyDown(with: event)
    }

    public override func keyUp(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " {
            spaceHeld = false
            updateCursor(at: convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
            return
        }
        super.keyUp(with: event)
    }

    static let toolShortcuts: [String: SketchTool] = [
        "v": .select, "h": .hand, "d": .draw, "p": .draw, "m": .highlight, "e": .eraser,
        "r": .rectangle, "o": .ellipse, "a": .arrow, "l": .line, "t": .text, "n": .note,
    ]

    /// ⌘ shortcuts that aren't in the app's Edit menu.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case ([.command], "d"): editor.duplicateSelection()
        case ([.command], "g"): editor.group()
        case ([.command, .shift], "g"): editor.ungroup()
        case ([.command], "f"): showFind()
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "="): editor.zoomIn(viewSize: bounds.size)
        case ([.command], "-"): editor.zoomOut(viewSize: bounds.size)
        case ([.command], "0"): editor.resetZoom(viewSize: bounds.size)
        case ([.command], "]"): editor.reorder(.front)
        case ([.command], "["): editor.reorder(.back)
        case ([.command, .shift], "l"): editor.toggleLock()
        case ([.command, .shift], "c"): copyAsPNG(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func cancelSession() {
        switch session {
        case .translate, .resize, .rotate, .erase, .create, .arrow, .bend: editor.cancelChange()
        default: break
        }
        session = nil
        needsDisplay = true
    }

    // MARK: Edit menu actions

    @objc public func delete(_ sender: Any?) { editor.deleteSelection() }
    @objc public override func selectAll(_ sender: Any?) { editor.selectAll() }

    @objc public func copy(_ sender: Any?) {
        syncTheme()
        SketchClipboard.write(editor.selectedShapes, editor: editor, renderer: renderer, store: store)
    }

    @objc public func cut(_ sender: Any?) {
        copy(sender)
        editor.deleteSelection()
    }

    @objc public func paste(_ sender: Any?) {
        let mouse = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        let center = bounds.contains(mouse) ? mouse : CGPoint(x: bounds.midX, y: bounds.midY)
        SketchClipboard.paste(into: editor, store: store, at: editor.screenToPage(center))
    }

    @objc public func copyAsPNG(_ sender: Any?) {
        syncTheme()
        let items = editor.selection.isEmpty ? editor.shapes : editor.selectedShapes
        guard let png = SketchExport.png(items, allShapes: editor.shapes, renderer: renderer, scale: 2) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): return !editor.selection.isEmpty
        default: return true
        }
    }

    // MARK: Context menu

    public override func menu(for event: NSEvent) -> NSMenu? {
        let page = pagePoint(event)
        if let hit = editor.hitTest(page, zoom: zoom), !editor.selection.contains(hit.id) {
            editor.tool = .select
            editor.setSelection(editor.expandGroups([hit.id]))
        }
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command], enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
            item.keyEquivalentModifierMask = modifiers
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let has = !editor.selection.isEmpty
        add("Cut", "x", enabled: has) { [weak self] in self?.cut(nil) }
        add("Copy", "c", enabled: has) { [weak self] in self?.copy(nil) }
        add("Paste", "v") { [weak self] in self?.paste(nil) }
        add("Duplicate", "d", enabled: has) { [weak self] in self?.editor.duplicateSelection() }
        add("Delete", "\u{8}", [], enabled: has) { [weak self] in self?.editor.deleteSelection() }
        menu.addItem(.separator())
        add("Copy as PNG", "c", [.command, .shift]) { [weak self] in self?.copyAsPNG(nil) }
        if has {
            menu.addItem(.separator())
            add("Group", "g", enabled: editor.selection.count > 1) { [weak self] in self?.editor.group() }
            add("Ungroup", "g", [.command, .shift], enabled: editor.selectedShapes.contains { $0.groupID != nil }) { [weak self] in self?.editor.ungroup() }
            add(editor.selectedShapes.allSatisfy(\.isLocked) ? "Unlock" : "Lock", "l", [.command, .shift]) { [weak self] in self?.editor.toggleLock() }
            menu.addItem(.separator())
            add("Bring to Front", "]") { [weak self] in self?.editor.reorder(.front) }
            add("Bring Forward", "]", []) { [weak self] in self?.editor.reorder(.forward) }
            add("Send Backward", "[", []) { [weak self] in self?.editor.reorder(.backward) }
            add("Send to Back", "[") { [weak self] in self?.editor.reorder(.back) }
            if editor.selection.count > 1 {
                menu.addItem(.separator())
                add("Align Left") { [weak self] in self?.editor.align(.left) }
                add("Align Centres Horizontally") { [weak self] in self?.editor.align(.centerX) }
                add("Align Right") { [weak self] in self?.editor.align(.right) }
                add("Align Top") { [weak self] in self?.editor.align(.top) }
                add("Align Middles") { [weak self] in self?.editor.align(.centerY) }
                add("Align Bottom") { [weak self] in self?.editor.align(.bottom) }
                add("Distribute Horizontally", enabled: editor.selection.count > 2) { [weak self] in self?.editor.distribute(horizontally: true) }
                add("Distribute Vertically", enabled: editor.selection.count > 2) { [weak self] in self?.editor.distribute(horizontally: false) }
            }
            menu.addItem(.separator())
            add("Flip Horizontally", "h", [.shift]) { [weak self] in self?.editor.flip(horizontally: true) }
            add("Flip Vertically", "v", [.shift]) { [weak self] in self?.editor.flip(horizontally: false) }
        }
        return menu
    }

    // MARK: Drag and drop

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        SketchClipboard.canImport(sender.draggingPasteboard) ? .copy : []
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = editor.screenToPage(convert(sender.draggingLocation, from: nil))
        return SketchClipboard.importImages(from: sender.draggingPasteboard, into: editor, store: store, at: point)
    }

    // MARK: Text editing

    public func beginTextEditing(_ id: String) {
        finishTextEditing()
        editor.beginTextEditing(id)
        guard let shape = editor.shape(id) else { return }
        syncTheme()
        let view = CanvasTextView(frame: .zero)
        view.delegate = self
        view.isRichText = true
        view.allowsUndo = true
        view.drawsBackground = false
        view.isFieldEditor = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.focusRingType = .none
        view.usesFindBar = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.shapeID = id
        view.onCommandReturn = { [weak self] in self?.commandReturn() }
        view.onEscape = { [weak self] in self?.finishTextEditing() }
        let attributed = TextLayout.attributed(shape, theme: renderer.theme)
        view.textStorage?.setAttributedString(attributed)
        let base = SketchFonts.font(shape.style.font, size: TextLayout.fontSize(shape, role: TextLayout.role(for: shape)))
        var typing: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: renderer.theme.nsColor(shape.kind == .note ? renderer.theme.noteText : renderer.theme.solid(shape.style.color))]
        if attributed.length > 0 {
            typing[.paragraphStyle] = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = SketchFonts.lineHeight
            paragraph.alignment = shape.kind == .text ? (shape.style.align == .start ? .left : shape.style.align == .end ? .right : .center) : .center
            typing[.paragraphStyle] = paragraph
        }
        view.typingAttributes = typing
        view.insertionPointColor = renderer.theme.nsColor(renderer.theme.selection)
        addSubview(view)
        textView = view
        textUndo = UndoManager()
        layoutTextView()
        window?.makeFirstResponder(view)
        view.selectAll(nil)
        needsDisplay = true
    }

    /// Positions the text view over the shape, scaled to the zoom so text matches the canvas.
    private func layoutTextView() {
        guard let view = textView, let id = view.shapeID, let shape = editor.shape(id) else { return }
        let rect = textRect(shape)
        let topLeft = editor.pageToScreen(shape.toPage(rect.origin))
        view.frameCenterRotation = 0
        view.setFrameSize(NSSize(width: rect.width * zoom, height: rect.height * zoom))
        view.setFrameOrigin(topLeft)
        view.setBoundsSize(rect.size)
        view.textContainer?.containerSize = NSSize(width: rect.width, height: .greatestFiniteMagnitude)
        if shape.rotation != 0 {
            view.frameCenterRotation = 0
            let center = editor.pageToScreen(shape.toPage(CGPoint(x: rect.midX, y: rect.midY)))
            view.setFrameOrigin(NSPoint(x: center.x - view.frame.width / 2, y: center.y - view.frame.height / 2))
            view.frameCenterRotation = -shape.rotation * 180 / .pi
        }
        // Centre vertically for labels and notes.
        if shape.kind != .text, let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            view.textContainerInset = NSSize(width: 0, height: max(0, (rect.height - used) / 2))
        }
    }

    /// The editable text area of a shape, in its local coordinates.
    private func textRect(_ shape: Shape) -> CGRect {
        switch shape.kind {
        case .text:
            return CGRect(x: TextLayout.textPadding, y: TextLayout.textPadding,
                          width: max(40, shape.width - TextLayout.textPadding * 2 + 40), height: max(20, shape.height - TextLayout.textPadding * 2))
        case .note:
            return CGRect(x: 0, y: 0, width: shape.width, height: shape.height).insetBy(dx: TextLayout.notePadding, dy: TextLayout.notePadding)
        case .arrow:
            let layout = Arrows.layout(shape, shapes: editor.lookup)
            let local = layout.middle - CGPoint(x: shape.x, y: shape.y)
            return CGRect(x: local.x - 130, y: local.y - 20, width: 260, height: 40)
        default:
            return CGRect(x: 0, y: 0, width: shape.width, height: shape.height).insetBy(dx: TextLayout.labelPadding, dy: TextLayout.labelPadding)
        }
    }

    public func textDidChange(_ notification: Notification) {
        guard let view = textView, let id = view.shapeID else { return }
        editor.liveText(id, attributed: view.attributedString())
        layoutTextView()
    }

    public func undoManager(for view: NSTextView) -> UndoManager? { textUndo }

    /// Commits and removes the text view.
    public func finishTextEditing() {
        guard let view = textView, let id = view.shapeID else { return }
        textView = nil
        let text = view.attributedString()
        view.delegate = nil
        view.removeFromSuperview()
        editor.endTextEditing()
        editor.commitText(id, attributed: text)
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    /// The editor ended editing (tool change, undo): close the text view.
    private func syncTextEditing() {
        if editor.editingTextID == nil, textView != nil { finishTextEditing() }
    }

    /// ⌘↩ finishes editing; in a sticky note it also starts the next note to the right.
    private func commandReturn() {
        guard let id = textView?.shapeID, let shape = editor.shape(id) else { return }
        finishTextEditing()
        if shape.kind == .note {
            var next = editor.newShape(.note, at: CGPoint(x: shape.x + shape.width + 20, y: shape.y), size: CGSize(width: shape.width, height: shape.width))
            next.style = shape.style
            next.scale = shape.scale
            editor.add([next], name: "Add Note")
            beginTextEditing(next.id)
        }
    }

    // MARK: Layout

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutTextView()
    }
}

/// The text view used for editing on the canvas.
final class CanvasTextView: NSTextView {
    var shapeID: String?
    var onCommandReturn: () -> Void = {}
    var onEscape: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return onEscape() }
        if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.contains(.command) { return onCommandReturn() }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

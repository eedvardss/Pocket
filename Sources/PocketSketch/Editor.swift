import AppKit
import Combine

public enum SketchTool: String, CaseIterable, Sendable {
    case select, hand, draw, highlight, eraser
    case rectangle, ellipse, diamond, triangle, arrow, line, text, note

    /// Pen-like tools stay selected after each use.
    public var isSticky: Bool { [.select, .hand, .draw, .highlight, .eraser].contains(self) }

    public var shapeKind: ShapeKind? {
        switch self {
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .diamond: .diamond
        case .triangle: .triangle
        case .arrow, .line: .arrow
        case .text: .text
        case .note: .note
        default: nil
        }
    }
}

public enum EraserMode: String, CaseIterable, Sendable {
    /// Removes every shape the eraser touches.
    case whole
    /// Cuts pen and highlighter strokes where the eraser passes; other shapes are removed whole.
    case partial
}

/// The document plus everything about editing it: selection, tools, styles, undo,
/// and the commands behind every menu item and shortcut. UI-free and unit-tested.
public final class SketchEditor: ObservableObject {
    // MARK: State

    /// Not @Published: the canvas redraws through `changed`, so drags don't re-render SwiftUI.
    public private(set) var document: SketchDocument
    @Published public private(set) var selection: [String] = []
    @Published public var tool: SketchTool = .draw {
        didSet { if tool != oldValue { endTextEditing(); if tool != .select { setSelection([]) } } }
    }
    @Published public var toolLocked = false
    @Published public var eraserMode: EraserMode = .whole
    /// Style for new shapes; also reflects the selection's style.
    @Published public var style = ShapeStyle()
    @Published public var showGrid = false
    @Published public var snapToGrid = false
    @Published public var snapToShapes = true
    @Published public private(set) var editingTextID: String?
    @Published public private(set) var enteredGroupID: String?
    /// Bumped after every committed change, for UI that summarises the document.
    @Published public private(set) var revision = 0

    public let gridSize: CGFloat = 10
    public let undoManager: UndoManager

    /// Called whenever the document or view state changes and the canvas should redraw.
    public var changed: () -> Void = {}
    /// Called after committed changes, for autosave.
    public var committed: (SketchDocument) -> Void = { _ in }
    /// Measures text for auto-sized shapes (injectable for tests).
    public var theme: SketchTheme = .light

    public init(document: SketchDocument = SketchDocument(), undoManager: UndoManager = UndoManager()) {
        self.document = document
        self.undoManager = undoManager
        undoManager.levelsOfUndo = 200
        normalizeAll()
    }

    // MARK: Pages

    public var pageIndex: Int { document.currentPageIndex }
    public var page: SketchPage { document.pages[pageIndex] }
    public var shapes: [Shape] { page.shapes }

    public var lookup: [String: Shape] {
        Dictionary(shapes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public func shape(_ id: String) -> Shape? { shapes.first { $0.id == id } }

    public var selectedShapes: [Shape] {
        let ids = Set(selection)
        return shapes.filter { ids.contains($0.id) }
    }

    /// Replaces the document (loading, undo/redo).
    public func load(_ newDocument: SketchDocument) {
        document = newDocument
        selection = selection.filter { id in shapes.contains { $0.id == id } }
        editingTextID = nil
        normalizeAll()
        changed()
    }

    public func selectPage(_ id: String) {
        guard document.pages.contains(where: { $0.id == id }), id != document.currentPageID else { return }
        endTextEditing()
        document.currentPageID = id
        selection = []
        enteredGroupID = nil
        revision += 1
        changed()
        committed(document)
    }

    @discardableResult
    public func addPage() -> String {
        var page = SketchPage(name: "Page \(document.pages.count + 1)")
        page.zoom = 1
        perform("New Page") { doc in doc.pages.append(page); doc.currentPageID = page.id }
        page = document.pages.last!
        selection = []
        return page.id
    }

    public func renamePage(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = document.pages.firstIndex(where: { $0.id == id }) else { return }
        perform("Rename Page") { $0.pages[index].name = trimmed }
    }

    /// Sets the current page's background ("#RRGGBB"), or nil to follow light/dark mode.
    public func setBackground(_ hex: String?) {
        // An unreadable colour is ignored rather than resetting the page to automatic.
        if let hex, SketchTheme.parseHex(hex) == nil { return }
        let value = hex.map { ($0.hasPrefix("#") ? $0 : "#" + $0).uppercased() }
        let index = pageIndex
        perform("Change Background") { $0.pages[index].background = value }
    }

    public func deletePage(_ id: String) {
        guard document.pages.count > 1, let index = document.pages.firstIndex(where: { $0.id == id }) else { return }
        perform("Delete Page") { doc in
            doc.pages.remove(at: index)
            if doc.currentPageID == id { doc.currentPageID = doc.pages[max(0, index - 1)].id }
        }
        selection = []
    }

    // MARK: Camera

    /// screen = (page + camera) × zoom
    public var camera: (x: CGFloat, y: CGFloat, zoom: CGFloat) {
        (page.cameraX, page.cameraY, page.zoom)
    }

    public static let zoomRange: ClosedRange<CGFloat> = 0.05...8
    public static let zoomSteps: [CGFloat] = [0.05, 0.1, 0.25, 0.5, 1, 2, 4, 8]

    /// Camera changes aren't undoable, but are saved with the page.
    public func setCamera(x: CGFloat, y: CGFloat, zoom: CGFloat) {
        let index = pageIndex
        document.pages[index].cameraX = x
        document.pages[index].cameraY = y
        document.pages[index].zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom))
        changed()
    }

    public func screenToPage(_ p: CGPoint) -> CGPoint {
        let c = camera
        return CGPoint(x: p.x / c.zoom - c.x, y: p.y / c.zoom - c.y)
    }

    public func pageToScreen(_ p: CGPoint) -> CGPoint {
        let c = camera
        return CGPoint(x: (p.x + c.x) * c.zoom, y: (p.y + c.y) * c.zoom)
    }

    /// Zooms to `zoom` keeping the screen point `anchor` fixed.
    public func zoom(to zoom: CGFloat, around anchor: CGPoint) {
        let c = camera
        let z = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom))
        setCamera(x: c.x + anchor.x / z - anchor.x / c.zoom, y: c.y + anchor.y / z - anchor.y / c.zoom, zoom: z)
    }

    public func pan(by delta: CGPoint) {
        let c = camera
        setCamera(x: c.x + delta.x / c.zoom, y: c.y + delta.y / c.zoom, zoom: c.zoom)
    }

    public func zoomIn(viewSize: CGSize) {
        let z = camera.zoom
        let next = Self.zoomSteps.first { $0 > z * 1.01 } ?? Self.zoomRange.upperBound
        zoom(to: next, around: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
    }

    public func zoomOut(viewSize: CGSize) {
        let z = camera.zoom
        let next = Self.zoomSteps.last { $0 < z / 1.01 } ?? Self.zoomRange.lowerBound
        zoom(to: next, around: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
    }

    public func resetZoom(viewSize: CGSize) {
        zoom(to: 1, around: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
    }

    /// Fits `bounds` in the view with tldraw's inset (min(128, 28% of the width)).
    public func zoom(toFit bounds: CGRect, viewSize: CGSize, maxZoom: CGFloat = 1) {
        guard !bounds.isNull, bounds.width > 0 || bounds.height > 0 else { return }
        let inset = min(128, viewSize.width * 0.28)
        let z = min(maxZoom, max(Self.zoomRange.lowerBound,
                                 min((viewSize.width - inset) / max(1, bounds.width), (viewSize.height - inset) / max(1, bounds.height))))
        setCamera(x: -bounds.minX + (viewSize.width - bounds.width * z) / 2 / z,
                  y: -bounds.minY + (viewSize.height - bounds.height * z) / 2 / z,
                  zoom: z)
    }

    public func zoomToFit(viewSize: CGSize) {
        zoom(toFit: contentBounds(shapes), viewSize: viewSize, maxZoom: 1)
    }

    public func zoomToSelection(viewSize: CGSize) {
        guard !selection.isEmpty else { return zoomToFit(viewSize: viewSize) }
        zoom(toFit: contentBounds(selectedShapes), viewSize: viewSize, maxZoom: 1)
    }

    public func contentBounds(_ items: [Shape]) -> CGRect {
        let all = lookup
        return items.reduce(CGRect.null) { rect, shape in
            if shape.kind == .arrow { return rect.union(CGRect.bounding(Arrows.layout(shape, shapes: all).polyline)) }
            return rect.union(ShapeGeometry.pageBounds(shape))
        }
    }

    // MARK: Changes and undo

    private var pendingSnapshot: (document: SketchDocument, selection: [String])?

    /// Applies a change to the document as one undo step.
    public func perform(_ name: String, _ change: (inout SketchDocument) -> Void) {
        let before = (document, selection)
        change(&document)
        normalizeAll()
        guard document != before.0 else { return changed() }
        registerUndo(name, before: before)
        finishCommit()
    }

    /// Mutates the current page's shapes in one undoable step.
    public func update(_ name: String, _ change: (inout [Shape]) -> Void) {
        let index = pageIndex
        perform(name) { change(&$0.pages[index].shapes) }
    }

    /// Starts a gesture (drag, stroke…): changes until `endChange` form one undo step.
    public func beginChange() {
        if pendingSnapshot == nil { pendingSnapshot = (document, selection) }
    }

    /// Applies an intermediate change during a gesture, without an undo step or save.
    public func live(_ change: (inout [Shape]) -> Void) {
        let index = pageIndex
        change(&document.pages[index].shapes)
        normalizeArrows()
        changed()
    }

    public func endChange(_ name: String) {
        guard let before = pendingSnapshot else { return }
        pendingSnapshot = nil
        normalizeAll()
        if document != before.document {
            registerUndo(name, before: before)
            finishCommit()
        } else {
            changed()
        }
    }

    /// Abandons a gesture, restoring the state it started from.
    public func cancelChange() {
        guard let before = pendingSnapshot else { return }
        pendingSnapshot = nil
        document = before.document
        selection = before.selection
        changed()
    }

    private func registerUndo(_ name: String, before: (document: SketchDocument, selection: [String])) {
        undoManager.registerUndo(withTarget: self) { editor in
            let redo = (editor.document, editor.selection)
            editor.restore(before)
            editor.registerUndo(name, before: redo)
        }
        undoManager.setActionName(name)
    }

    private func restore(_ snapshot: (document: SketchDocument, selection: [String])) {
        endTextEditing(commit: false)
        // Keep the current camera: undo shouldn't jump the view.
        var restored = snapshot.document
        for index in restored.pages.indices {
            if let current = document.pages.first(where: { $0.id == restored.pages[index].id }) {
                restored.pages[index].cameraX = current.cameraX
                restored.pages[index].cameraY = current.cameraY
                restored.pages[index].zoom = current.zoom
            }
        }
        document = restored
        selection = snapshot.selection.filter { id in shapes.contains { $0.id == id } }
        normalizeAll()
        finishCommit()
    }

    private func finishCommit() {
        revision += 1
        syncStyleFromSelection()
        changed()
        committed(document)
    }

    // MARK: Normalisation

    /// Keeps derived values right: text sizes, note heights, arrow ends, dangling bindings.
    private func normalizeAll() {
        for p in document.pages.indices {
            let ids = Set(document.pages[p].shapes.map(\.id))
            for i in document.pages[p].shapes.indices {
                var shape = document.pages[p].shapes[i]
                switch shape.kind {
                case .text:
                    let size = TextLayout.textShapeSize(shape, theme: theme)
                    if shape.width != size.width || shape.height != size.height {
                        if shape.autoSize ?? true {
                            shape.width = size.width
                        }
                        shape.height = size.height
                    }
                case .note:
                    let height = TextLayout.noteHeight(shape, theme: theme)
                    if height != shape.height { shape.height = height }
                case .arrow:
                    if let b = shape.startBinding, !ids.contains(b.shapeID) { shape.startBinding = nil }
                    if let b = shape.endBinding, !ids.contains(b.shapeID) { shape.endBinding = nil }
                default:
                    break
                }
                if shape != document.pages[p].shapes[i] { document.pages[p].shapes[i] = shape }
            }
        }
        normalizeArrows()
    }

    /// Stores each bound arrow's resolved ends so its frame (and culling) stays right.
    private func normalizeArrows() {
        let index = pageIndex
        let all = lookup
        for i in document.pages[index].shapes.indices where document.pages[index].shapes[i].kind == .arrow {
            var arrow = document.pages[index].shapes[i]
            guard arrow.startBinding != nil || arrow.endBinding != nil else { continue }
            let layout = Arrows.layout(arrow, shapes: all)
            Self.setArrowEnds(&arrow, start: layout.start, end: layout.end)
            if arrow != document.pages[index].shapes[i] { document.pages[index].shapes[i] = arrow }
        }
    }

    /// Sets an arrow's ends in page space, keeping its frame around them.
    public static func setArrowEnds(_ arrow: inout Shape, start: CGPoint, end: CGPoint) {
        let minX = min(start.x, end.x), minY = min(start.y, end.y)
        arrow.rotation = 0
        arrow.x = minX
        arrow.y = minY
        arrow.width = max(1, abs(end.x - start.x))
        arrow.height = max(1, abs(end.y - start.y))
        arrow.start = CGPoint(x: start.x - minX, y: start.y - minY)
        arrow.end = CGPoint(x: end.x - minX, y: end.y - minY)
    }

    // MARK: Selection

    public func setSelection(_ ids: [String]) {
        let unique = ids.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard unique != selection else { return }
        selection = unique
        if unique.isEmpty { enteredGroupID = nil }
        syncStyleFromSelection()
        changed()
    }

    public func selectAll() {
        tool = .select
        setSelection(shapes.filter { !$0.isLocked }.map(\.id))
    }

    /// Expands ids to whole groups (unless editing inside that group).
    public func expandGroups(_ ids: [String]) -> [String] {
        var result: [String] = []
        for id in ids {
            guard let shape = shape(id) else { continue }
            if let group = shape.groupID, group != enteredGroupID {
                result += shapes.filter { $0.groupID == group }.map(\.id)
            } else {
                result.append(id)
            }
        }
        return result.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    public func enterGroup(of id: String) {
        enteredGroupID = shape(id)?.groupID
    }

    /// The selection's style becomes the current style, so the panel shows what's selected.
    private func syncStyleFromSelection() {
        if let first = selectedShapes.first, first.style != style {
            style = first.style
        }
    }

    // MARK: Hit-testing

    /// The topmost shape at a page point (tldraw's rules: edges and fills first, then the
    /// smallest hollow shape containing the point).
    public func hitTest(_ point: CGPoint, zoom: CGFloat, includeLocked: Bool = false, excluding: Set<String> = []) -> Shape? {
        let tolerance = 4.5 / zoom
        let all = lookup
        var hollowCandidate: (shape: Shape, area: CGFloat)?
        for shape in shapes.reversed() where (includeLocked || !shape.isLocked) && !excluding.contains(shape.id) {
            let arrowPath = shape.kind == .arrow ? Arrows.layout(shape, shapes: all).polyline : nil
            if ShapeGeometry.hits(shape, point, tolerance: tolerance, arrowPath: arrowPath) { return shape }
            if ShapeGeometry.containsInside(shape, point) {
                let area = shape.width * shape.height
                if hollowCandidate == nil || area < hollowCandidate!.area { hollowCandidate = (shape, area) }
            }
        }
        return hollowCandidate?.shape
    }

    public func shapesInBrush(_ brush: CGRect, contain: Bool) -> [String] {
        let all = lookup
        return shapes.filter { shape in
            guard !shape.isLocked else { return false }
            let arrowPath = shape.kind == .arrow ? Arrows.layout(shape, shapes: all).polyline : nil
            return ShapeGeometry.isSelected(by: brush, shape, contain: contain, arrowPath: arrowPath)
        }.map(\.id)
    }

    // MARK: Creating shapes

    /// Adds shapes at the top of the page and selects them.
    public func add(_ newShapes: [Shape], name: String = "Add", select: Bool = true) {
        update(name) { $0 += newShapes }
        if select { setSelection(newShapes.map(\.id)) }
    }

    public func newShape(_ kind: ShapeKind, at point: CGPoint, size: CGSize) -> Shape {
        var s = style
        if kind == .note {
            s.fill = .solid
            if s.color == .black || s.color == .white { s.color = .yellow }
        }
        var shape = Shape(kind: kind, frame: CGRect(origin: point, size: size), style: s)
        if kind == .text { shape.autoSize = true; shape.text = "" }
        if kind == .note { shape.text = "" }
        return shape
    }

    /// Called after a creation tool finishes: back to select unless the tool is sticky or locked.
    public func didCreateWithCurrentTool() {
        if !tool.isSticky && !toolLocked {
            let keep = selection
            tool = .select
            setSelection(keep)
        }
    }

    // MARK: Styles

    /// Applies a style change to the selection (if any) and to new shapes.
    public func setStyle(_ change: (inout ShapeStyle) -> Void) {
        change(&style)
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        update("Change Style") { shapes in
            for i in shapes.indices where ids.contains(shapes[i].id) {
                var s = shapes[i].style
                change(&s)
                shapes[i].style = s
            }
        }
    }

    // MARK: Editing commands

    public func deleteSelection() {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        update("Delete") { $0.removeAll { ids.contains($0.id) && !$0.isLocked } }
        setSelection([])
    }

    public func duplicateSelection(offset: CGPoint? = nil) {
        let items = selectedShapes
        guard !items.isEmpty else { return }
        let bounds = contentBounds(items)
        let delta = offset ?? CGPoint(x: bounds.width + 10, y: 0)
        let copies = Self.copies(of: items, offset: delta)
        add(copies, name: "Duplicate")
    }

    /// Fresh copies with new ids; bindings and groups between copied shapes are kept.
    public static func copies(of items: [Shape], offset: CGPoint) -> [Shape] {
        var idMap: [String: String] = [:]
        var groupMap: [String: String] = [:]
        for shape in items { idMap[shape.id] = Shape.newID() }
        return items.map { shape in
            var copy = shape
            copy.id = idMap[shape.id]!
            copy.x += offset.x
            copy.y += offset.y
            copy.locked = nil
            if let group = shape.groupID {
                copy.groupID = groupMap[group] ?? { let g = "group:" + UUID().uuidString.lowercased(); groupMap[group] = g; return g }()
            }
            if var b = copy.startBinding {
                if let mapped = idMap[b.shapeID] { b.shapeID = mapped; copy.startBinding = b } else { copy.startBinding = nil }
            }
            if var b = copy.endBinding {
                if let mapped = idMap[b.shapeID] { b.shapeID = mapped; copy.endBinding = b } else { copy.endBinding = nil }
            }
            return copy
        }
    }

    public func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        update("Move") { shapes in
            for i in shapes.indices where ids.contains(shapes[i].id) && !shapes[i].isLocked {
                Self.translate(&shapes[i], by: CGPoint(x: dx, y: dy))
            }
        }
    }

    /// Moves a shape; bound arrow ends stay attached.
    public static func translate(_ shape: inout Shape, by delta: CGPoint) {
        shape.x += delta.x
        shape.y += delta.y
    }

    public func group() {
        let ids = Set(selection)
        guard ids.count > 1 else { return }
        let groupID = "group:" + UUID().uuidString.lowercased()
        update("Group") { shapes in
            for i in shapes.indices where ids.contains(shapes[i].id) { shapes[i].groupID = groupID }
        }
    }

    public func ungroup() {
        let ids = Set(selection)
        update("Ungroup") { shapes in
            for i in shapes.indices where ids.contains(shapes[i].id) { shapes[i].groupID = nil }
        }
        enteredGroupID = nil
    }

    public func toggleLock() {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        let lock = !selectedShapes.allSatisfy(\.isLocked)
        update(lock ? "Lock" : "Unlock") { shapes in
            for i in shapes.indices where ids.contains(shapes[i].id) { shapes[i].locked = lock ? true : nil }
        }
        if lock { setSelection([]) }
    }

    public enum Reorder { case forward, backward, front, back }

    public func reorder(_ direction: Reorder) {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        update("Arrange") { shapes in
            switch direction {
            case .front:
                let moving = shapes.filter { ids.contains($0.id) }
                shapes.removeAll { ids.contains($0.id) }
                shapes += moving
            case .back:
                let moving = shapes.filter { ids.contains($0.id) }
                shapes.removeAll { ids.contains($0.id) }
                shapes.insert(contentsOf: moving, at: 0)
            case .forward:
                for i in stride(from: shapes.count - 2, through: 0, by: -1) where ids.contains(shapes[i].id) && !ids.contains(shapes[i + 1].id) {
                    shapes.swapAt(i, i + 1)
                }
            case .backward:
                for i in 1..<max(1, shapes.count) where ids.contains(shapes[i].id) && !ids.contains(shapes[i - 1].id) {
                    shapes.swapAt(i, i - 1)
                }
            }
        }
    }

    public enum Alignment { case left, centerX, right, top, centerY, bottom }

    public func align(_ alignment: Alignment) {
        let items = selectedShapes.filter { !$0.isLocked }
        guard items.count > 1 else { return }
        let all = contentBounds(items)
        update("Align") { shapes in
            for i in shapes.indices where items.contains(where: { $0.id == shapes[i].id }) {
                let b = ShapeGeometry.pageBounds(shapes[i])
                let delta: CGPoint = switch alignment {
                case .left: CGPoint(x: all.minX - b.minX, y: 0)
                case .centerX: CGPoint(x: all.midX - b.midX, y: 0)
                case .right: CGPoint(x: all.maxX - b.maxX, y: 0)
                case .top: CGPoint(x: 0, y: all.minY - b.minY)
                case .centerY: CGPoint(x: 0, y: all.midY - b.midY)
                case .bottom: CGPoint(x: 0, y: all.maxY - b.maxY)
                }
                Self.translate(&shapes[i], by: delta)
            }
        }
    }

    public func distribute(horizontally: Bool) {
        let items = selectedShapes.filter { !$0.isLocked }
        guard items.count > 2 else { return }
        let sorted = items.sorted {
            let a = ShapeGeometry.pageBounds($0), b = ShapeGeometry.pageBounds($1)
            return horizontally ? a.midX < b.midX : a.midY < b.midY
        }
        let bounds = sorted.map { ShapeGeometry.pageBounds($0) }
        let total = horizontally ? bounds.reduce(0) { $0 + $1.width } : bounds.reduce(0) { $0 + $1.height }
        let span = horizontally ? bounds.last!.maxX - bounds.first!.minX : bounds.last!.maxY - bounds.first!.minY
        let gap = (span - total) / CGFloat(sorted.count - 1)
        var cursor = horizontally ? bounds.first!.minX : bounds.first!.minY
        var targets: [String: CGFloat] = [:]
        for (shape, b) in zip(sorted, bounds) {
            targets[shape.id] = cursor - (horizontally ? b.minX : b.minY)
            cursor += (horizontally ? b.width : b.height) + gap
        }
        update("Distribute") { shapes in
            for i in shapes.indices {
                if let d = targets[shapes[i].id] {
                    Self.translate(&shapes[i], by: horizontally ? CGPoint(x: d, y: 0) : CGPoint(x: 0, y: d))
                }
            }
        }
    }

    public func flip(horizontally: Bool) {
        let items = selectedShapes.filter { !$0.isLocked }
        guard !items.isEmpty else { return }
        let box = contentBounds(items)
        update("Flip") { shapes in
            for i in shapes.indices where items.contains(where: { $0.id == shapes[i].id }) {
                Transforms.scale(&shapes[i], from: box, to: box, sx: horizontally ? -1 : 1, sy: horizontally ? 1 : -1)
            }
        }
    }

    /// Switches selected arrows between straight, curved and elbow routing.
    public func setArrowRouting(elbow: Bool) {
        let ids = Set(selection)
        update(elbow ? "Elbow Arrow" : "Straight Arrow") { shapes in
            for i in shapes.indices where ids.contains(shapes[i].id) && shapes[i].kind == .arrow {
                shapes[i].elbow = elbow ? true : nil
                if elbow { shapes[i].bend = nil }
            }
        }
    }

    // MARK: Text editing state

    public func beginTextEditing(_ id: String) {
        guard let shape = shape(id), shape.kind == .text || shape.hasLabel else { return }
        tool = .select
        setSelection([id])
        editingTextID = id
        changed()
    }

    /// Stores edited text. Empty text shapes are removed; empty labels are cleared.
    public func commitText(_ id: String, attributed: NSAttributedString) {
        let plain = attributed.string
        let rich = Self.richTextData(attributed)
        guard let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        let original = shapes[index]
        let isEmpty = plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        update("Edit Text") { shapes in
            if original.kind == .text && isEmpty {
                shapes.removeAll { $0.id == id }
                return
            }
            if let i = shapes.firstIndex(where: { $0.id == id }) {
                shapes[i].text = isEmpty && original.kind != .note ? nil : plain
                shapes[i].richText = isEmpty ? nil : rich
            }
        }
        if original.kind == .text && isEmpty { setSelection([]) }
    }

    /// Live update while typing, so the shape grows with the text.
    public func liveText(_ id: String, attributed: NSAttributedString) {
        live { shapes in
            if let i = shapes.firstIndex(where: { $0.id == id }) {
                shapes[i].text = attributed.string
                shapes[i].richText = Self.richTextData(attributed)
                switch shapes[i].kind {
                case .text:
                    let size = TextLayout.textShapeSize(shapes[i], theme: theme)
                    if shapes[i].autoSize ?? true { shapes[i].width = size.width }
                    shapes[i].height = size.height
                case .note:
                    shapes[i].height = TextLayout.noteHeight(shapes[i], theme: theme)
                default: break
                }
            }
        }
    }

    public func endTextEditing(commit: Bool = true) {
        guard editingTextID != nil else { return }
        editingTextID = nil
        changed()
    }

    /// RTF only when there's formatting worth keeping; plain text otherwise.
    static func richTextData(_ text: NSAttributedString) -> Data? {
        var hasFormatting = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            if let font = attributes[.font] as? NSFont, !font.fontDescriptor.symbolicTraits.intersection([.bold, .italic]).isEmpty {
                hasFormatting = true
            }
            if (attributes[.underlineStyle] as? Int ?? 0) != 0 || (attributes[.strikethroughStyle] as? Int ?? 0) != 0 {
                hasFormatting = true
            }
            if hasFormatting { stop.pointee = true }
        }
        guard hasFormatting else { return nil }
        return try? text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    // MARK: Find

    public struct FindResult: Equatable {
        public var pageID: String
        public var shapeID: String
    }

    /// Shapes whose text contains `query` (case- and accent-insensitive), across all pages.
    public func find(_ query: String) -> [FindResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var results: [FindResult] = []
        for page in document.pages {
            for shape in page.shapes {
                if let text = shape.text, text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    results.append(FindResult(pageID: page.id, shapeID: shape.id))
                }
            }
        }
        return results
    }

    public func reveal(_ result: FindResult, viewSize: CGSize) {
        selectPage(result.pageID)
        tool = .select
        setSelection([result.shapeID])
        if let shape = shape(result.shapeID) {
            let bounds = ShapeGeometry.pageBounds(shape)
            zoom(toFit: bounds, viewSize: viewSize, maxZoom: max(1, camera.zoom))
        }
    }
}

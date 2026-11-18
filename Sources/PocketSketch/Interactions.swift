import CoreGraphics
import Foundation

/// A rectangle with a rotation: the selection frame and its handles.
public struct OrientedBox: Equatable {
    public var center: CGPoint
    public var size: CGSize
    public var rotation: CGFloat

    public init(center: CGPoint, size: CGSize, rotation: CGFloat) {
        self.center = center
        self.size = size
        self.rotation = rotation
    }

    /// Point at normalised position (0…1, 0…1) of the box, in page space.
    public func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        center + CGPoint(x: (u - 0.5) * size.width, y: (v - 0.5) * size.height).rotated(by: rotation)
    }

    public func toLocal(_ p: CGPoint) -> CGPoint {
        (p - center).rotated(by: -rotation)
    }
}

public enum Handle: Equatable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case rotate
    case arrowStart, arrowEnd, arrowBend

    /// Normalised position on the box for resize handles.
    public var position: (u: CGFloat, v: CGFloat)? {
        switch self {
        case .topLeft: (0, 0)
        case .top: (0.5, 0)
        case .topRight: (1, 0)
        case .right: (1, 0.5)
        case .bottomRight: (1, 1)
        case .bottom: (0.5, 1)
        case .bottomLeft: (0, 1)
        case .left: (0, 0.5)
        default: nil
        }
    }

    public static let resizeHandles: [Handle] = [.topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]
    public var isCorner: Bool { [.topLeft, .topRight, .bottomRight, .bottomLeft].contains(self) }
}

public extension SketchEditor {
    /// The selection frame: rotated with a single shape, axis-aligned for several.
    var selectionBox: OrientedBox? {
        let items = selectedShapes
        guard !items.isEmpty else { return nil }
        if items.count == 1, let shape = items.first, shape.kind != .arrow {
            return OrientedBox(center: shape.center, size: CGSize(width: shape.width, height: shape.height), rotation: shape.rotation)
        }
        let bounds = contentBounds(items)
        return OrientedBox(center: bounds.center, size: bounds.size, rotation: 0)
    }

    /// Binding for an arrow end over `target` at page point `point`.
    func binding(to target: Shape, at point: CGPoint, exact: Bool) -> ArrowBinding {
        let local = target.toLocal(point)
        let anchor = CGPoint(x: min(1, max(0, local.x / max(1, target.width))), y: min(1, max(0, local.y / max(1, target.height))))
        // Aiming near the middle binds to the centre; elsewhere binds to that exact spot.
        let nearCentre = abs(anchor.x - 0.5) < 0.2 && abs(anchor.y - 0.5) < 0.2
        return ArrowBinding(shapeID: target.id, anchor: anchor, isPrecise: exact || !nearCentre, isExact: exact)
    }

    /// The shape an arrow end would attach to at `point`.
    func bindingTarget(at point: CGPoint, zoom: CGFloat, excluding: Set<String>) -> Shape? {
        guard let hit = hitTest(point, zoom: zoom, excluding: excluding) else { return nil }
        return hit.kind == .arrow ? nil : hit
    }
}

// MARK: - Sessions

/// Moving the selection, with alignment guides, grid snapping, ⇧ axis lock and ⌥ duplicate.
public final class TranslateSession {
    let editor: SketchEditor
    let start: CGPoint
    var originals: [String: CGPoint] = [:]
    let startBounds: CGRect
    let others: [CGRect]
    public private(set) var guides: [Snapping.Guide] = []

    public init(editor: SketchEditor, start: CGPoint, duplicate: Bool) {
        self.editor = editor
        self.start = start
        editor.beginChange()
        if duplicate {
            let copies = SketchEditor.copies(of: editor.selectedShapes, offset: .zero)
            editor.live { $0 += copies }
            editor.setSelection(copies.map(\.id))
        }
        let selected = Set(editor.selection)
        // Arrows moved without their targets let go of them.
        editor.live { shapes in
            for i in shapes.indices where selected.contains(shapes[i].id) && shapes[i].kind == .arrow {
                if let b = shapes[i].startBinding, !selected.contains(b.shapeID) { shapes[i].startBinding = nil }
                if let b = shapes[i].endBinding, !selected.contains(b.shapeID) { shapes[i].endBinding = nil }
            }
        }
        for shape in editor.selectedShapes where !shape.isLocked { originals[shape.id] = CGPoint(x: shape.x, y: shape.y) }
        startBounds = editor.contentBounds(editor.selectedShapes)
        others = editor.shapes.filter { !selected.contains($0.id) }.map { ShapeGeometry.pageBounds($0) }
    }

    public func update(_ point: CGPoint, zoom: CGFloat, axisLock: Bool, snap: Bool) {
        var delta = point - start
        if axisLock {
            if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 }
        }
        guides = []
        if editor.snapToGrid {
            let moved = startBounds.origin + delta
            delta = delta + (Snapping.grid(moved, size: editor.gridSize) - moved)
        } else if snap && editor.snapToShapes {
            let result = Snapping.snap(moving: startBounds.offsetBy(dx: delta.x, dy: delta.y), against: others, threshold: 8 / zoom)
            delta = delta + result.delta
            guides = result.guides
        }
        let originals = originals
        editor.live { shapes in
            for i in shapes.indices {
                if let o = originals[shapes[i].id] {
                    shapes[i].x = o.x + delta.x
                    shapes[i].y = o.y + delta.y
                }
            }
        }
    }

    public func end() {
        guides = []
        editor.endChange("Move")
    }
}

/// Resizing with any of the eight handles; ⇧ keeps proportions, ⌥ resizes from the centre.
public final class ResizeSession {
    let editor: SketchEditor
    let handle: Handle
    let box: OrientedBox
    let originals: [Shape]

    public init(editor: SketchEditor, handle: Handle, box: OrientedBox) {
        self.editor = editor
        self.handle = handle
        self.box = box
        editor.beginChange()
        originals = editor.selectedShapes.filter { !$0.isLocked }
    }

    public func update(_ point: CGPoint, keepAspect: Bool, fromCentre: Bool) {
        guard let (u, v) = handle.position else { return }
        var p = point
        if editor.snapToGrid { p = Snapping.grid(p, size: editor.gridSize) }
        let local = box.toLocal(p)
        let half = CGPoint(x: box.size.width / 2, y: box.size.height / 2)
        let movesX = u != 0.5, movesY = v != 0.5
        // Fixed edges (or the centre) in local coordinates.
        let fixedX = fromCentre ? 0 : (u == 0 ? half.x : -half.x)
        let fixedY = fromCentre ? 0 : (v == 0 ? half.y : -half.y)
        let originalX = (u - 0.5) * box.size.width
        let originalY = (v - 0.5) * box.size.height

        var sx: CGFloat = movesX ? (local.x - fixedX) / max(0.0001, originalX - fixedX) : 1
        var sy: CGFloat = movesY ? (local.y - fixedY) / max(0.0001, originalY - fixedY) : 1
        if originalX - fixedX < 0 && movesX { sx = (local.x - fixedX) / (originalX - fixedX) }
        if originalY - fixedY < 0 && movesY { sy = (local.y - fixedY) / (originalY - fixedY) }

        let single = originals.count == 1 ? originals[0] : nil
        let locksAspect = keepAspect || originals.contains { $0.kind == .image || $0.kind == .note }
            || (single?.kind == .text && handle.isCorner)
        if locksAspect {
            if movesX && movesY {
                let s = max(abs(sx), abs(sy))
                sx = s * (sx < 0 ? -1 : 1)
                sy = s * (sy < 0 ? -1 : 1)
            } else if movesX {
                sy = abs(sx)
            } else {
                sx = abs(sy)
            }
        }
        let anchor = box.center + CGPoint(x: fixedX, y: fixedY).rotated(by: box.rotation)

        // Dragging a text box's side changes its wrapping width instead of scaling the font.
        if let text = single, text.kind == .text, !handle.isCorner, movesX, !keepAspect {
            editor.live { shapes in
                guard let i = shapes.firstIndex(where: { $0.id == text.id }) else { return }
                var s = text
                let newWidth = max(20, abs(text.width * sx))
                let shift = CGPoint(x: (newWidth - text.width) / 2 * (u == 0 ? -1 : 1) * (fromCentre ? 0 : 1), y: 0).rotated(by: text.rotation)
                s.autoSize = false
                s.width = newWidth
                s.x = text.center.x + shift.x - newWidth / 2
                s.y = text.center.y + shift.y - text.height / 2
                shapes[i] = s
            }
            return
        }

        let originals = originals
        let rotation = box.rotation
        editor.live { shapes in
            for original in originals {
                guard let i = shapes.firstIndex(where: { $0.id == original.id }) else { continue }
                var s = original
                Transforms.scale(&s, anchor: anchor, sx: sx, sy: sy, axis: rotation)
                shapes[i] = s
            }
        }
    }

    public func end() { editor.endChange("Resize") }
}

/// Rotating around the selection's centre; ⇧ snaps to 15°.
public final class RotateSession {
    let editor: SketchEditor
    let center: CGPoint
    let startAngle: CGFloat
    let baseRotation: CGFloat
    let originals: [Shape]

    public init(editor: SketchEditor, start: CGPoint, box: OrientedBox) {
        self.editor = editor
        center = box.center
        startAngle = (start - box.center).angle
        baseRotation = box.rotation
        editor.beginChange()
        originals = editor.selectedShapes.filter { !$0.isLocked }
    }

    public private(set) var angle: CGFloat = 0

    public func update(_ point: CGPoint, snap: Bool) {
        var delta = (point - center).angle - startAngle
        if snap {
            delta = Geometry.snapAngle(baseRotation + delta) - baseRotation
        }
        angle = delta
        let originals = originals, center = center
        editor.live { shapes in
            for original in originals {
                guard let i = shapes.firstIndex(where: { $0.id == original.id }) else { continue }
                var s = original
                Transforms.rotate(&s, around: center, by: delta)
                shapes[i] = s
            }
        }
    }

    public func end() { editor.endChange("Rotate") }
}

/// Marquee selection. Touching selects; with ⌘ shapes must be fully inside.
public final class BrushSession {
    let editor: SketchEditor
    let start: CGPoint
    let initial: [String]
    public private(set) var rect: CGRect

    public init(editor: SketchEditor, start: CGPoint, additive: Bool) {
        self.editor = editor
        self.start = start
        initial = additive ? editor.selection : []
        rect = CGRect(origin: start, size: .zero)
    }

    public func update(_ point: CGPoint, contain: Bool) {
        rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
        editor.setSelection(editor.expandGroups(initial + editor.shapesInBrush(rect, contain: contain)))
    }
}

/// Drawing with the pen or highlighter. The stroke stays out of the document until it's finished.
public final class FreehandSession {
    let editor: SketchEditor
    public private(set) var shape: Shape
    let origin: CGPoint

    public init(editor: SketchEditor, kind: ShapeKind, start: CGPoint, pressure: CGFloat?, isPen: Bool) {
        self.editor = editor
        origin = start
        var style = editor.style
        if kind == .highlight, style.color == .black { style.color = .yellow }
        shape = Shape(kind: kind, frame: CGRect(origin: start, size: CGSize(width: 1, height: 1)), style: style)
        shape.isPen = isPen ? true : nil
        shape.points = [StrokePoint(x: 0, y: 0, pressure: Self.pressure(pressure, isPen: isPen))]
    }

    static func pressure(_ value: CGFloat?, isPen: Bool) -> CGFloat {
        // tldraw stores pen pressure × 1.25 (pens rarely reach full pressure); mice get 0.5.
        guard isPen, let value else { return 0.5 }
        return min(1, max(0.025, value * 1.25))
    }

    public func add(_ point: CGPoint, pressure: CGFloat?) {
        let local = point - origin
        if let last = shape.points?.last, abs(last.x - local.x) < 0.01, abs(last.y - local.y) < 0.01 { return }
        // Read isPen first: appending while reading `shape` is an exclusivity violation.
        let value = Self.pressure(pressure, isPen: shape.isPen == true)
        shape.points?.append(StrokePoint(x: local.x, y: local.y, pressure: value))
    }

    /// Page-space bounds of the stroke so far (for redrawing just this area).
    public var bounds: CGRect {
        CGRect.bounding((shape.points ?? []).map { $0.point + origin })
    }

    /// Adds the finished stroke to the document as one undo step.
    @discardableResult
    public func end(zoom: CGFloat) -> Shape? {
        guard var points = shape.points, !points.isEmpty else { return nil }
        let minX = points.map(\.x).min()!, minY = points.map(\.y).min()!
        points = points.map { StrokePoint(x: $0.x - minX, y: $0.y - minY, pressure: $0.pressure) }
        let maxX = points.map(\.x).max()!, maxY = points.map(\.y).max()!
        var finished = shape
        finished.points = points
        finished.x = origin.x + minX
        finished.y = origin.y + minY
        finished.width = max(1, maxX)
        finished.height = max(1, maxY)
        // A stroke that ends near where it began is closed, so it can be filled.
        let length = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.point.distance(to: $1.1.point) }
        let sw = finished.strokeWidth
        if points.count > 3, length > sw * 4,
           points.first!.point.distance(to: points.last!.point) < (6 + 2 * (0.8 * sw).squareRoot() + 6 / max(0.1, zoom)) {
            finished.isClosed = true
        }
        editor.add([finished], name: shape.kind == .highlight ? "Highlight" : "Draw", select: false)
        return finished
    }
}

/// Erasing. Whole mode removes touched shapes on release; partial mode cuts pen and
/// highlighter strokes as the eraser passes, and removes other shapes whole.
public final class EraseSession {
    let editor: SketchEditor
    let mode: EraserMode
    var last: CGPoint
    public private(set) var pending: Set<String> = []
    public private(set) var trail: [CGPoint]

    public init(editor: SketchEditor, start: CGPoint, mode: EraserMode) {
        self.editor = editor
        self.mode = mode
        last = start
        trail = [start]
        editor.beginChange()
    }

    public func update(_ point: CGPoint, zoom: CGFloat) {
        let a = last, b = point
        last = point
        trail.append(point)
        if trail.count > 24 { trail.removeFirst(trail.count - 24) }
        let tolerance = 6 / zoom
        let all = editor.lookup
        var cuts: [(Shape, [[StrokePoint]])] = []
        for shape in editor.shapes where !shape.isLocked && !pending.contains(shape.id) {
            let arrowPath = shape.kind == .arrow ? Arrows.layout(shape, shapes: all).polyline : nil
            guard ShapeGeometry.renderBounds(shape).insetBy(dx: -tolerance, dy: -tolerance).intersects(CGRect.bounding([a, b]).insetBy(dx: -tolerance, dy: -tolerance)),
                  ShapeGeometry.intersects(shape, segmentFrom: a, to: b, tolerance: tolerance, arrowPath: arrowPath)
            else { continue }
            if mode == .partial, shape.isFreehand {
                cuts.append((shape, Self.cut(shape, from: a, to: b, radius: tolerance + shape.strokeWidth / 2)))
            } else {
                pending.insert(shape.id)
            }
        }
        guard !cuts.isEmpty else { return editor.changed() }
        editor.live { shapes in
            for (original, runs) in cuts {
                guard let index = shapes.firstIndex(where: { $0.id == original.id }) else { continue }
                let pieces = runs.enumerated().map { offset, run in
                    Self.piece(of: original, points: run, keepID: offset == 0)
                }
                shapes.replaceSubrange(index...index, with: pieces)
            }
        }
    }

    public func end() {
        let ids = pending
        pending = []
        if !ids.isEmpty {
            editor.live { $0.removeAll { ids.contains($0.id) } }
        }
        editor.endChange("Erase")
    }

    /// Splits a stroke where the eraser segment passes within `radius`.
    static func cut(_ shape: Shape, from a: CGPoint, to b: CGPoint, radius: CGFloat) -> [[StrokePoint]] {
        let localA = shape.toLocal(a), localB = shape.toLocal(b)
        // Resample so the eraser can't slip between widely spaced points.
        var points: [StrokePoint] = []
        let source = shape.points ?? []
        for (index, point) in source.enumerated() {
            if index > 0 {
                let previous = source[index - 1]
                let length = previous.point.distance(to: point.point)
                let steps = Int(length / max(0.5, radius / 2))
                if steps > 1 {
                    for step in 1..<steps {
                        let t = CGFloat(step) / CGFloat(steps)
                        points.append(StrokePoint(x: previous.x + (point.x - previous.x) * t, y: previous.y + (point.y - previous.y) * t,
                                                  pressure: previous.pressure + (point.pressure - previous.pressure) * t))
                    }
                }
            }
            points.append(point)
        }
        var runs: [[StrokePoint]] = [[]]
        for point in points {
            if Geometry.distance(point.point, toSegment: localA, localB) <= radius {
                if !(runs.last?.isEmpty ?? true) { runs.append([]) }
            } else {
                runs[runs.count - 1].append(point)
            }
        }
        return runs.filter { $0.count >= 2 }
    }

    /// A new stroke from part of another, baked into page space so rotation is kept.
    static func piece(of original: Shape, points: [StrokePoint], keepID: Bool) -> Shape {
        let page = points.map { (original.toPage($0.point), $0.pressure) }
        let minX = page.map(\.0.x).min()!, minY = page.map(\.0.y).min()!
        var shape = original
        if !keepID { shape.id = Shape.newID() }
        shape.rotation = 0
        shape.isClosed = nil
        shape.points = page.map { StrokePoint(x: $0.0.x - minX, y: $0.0.y - minY, pressure: $0.1) }
        shape.x = minX
        shape.y = minY
        shape.width = max(1, page.map(\.0.x).max()! - minX)
        shape.height = max(1, page.map(\.0.y).max()! - minY)
        return shape
    }
}

/// Dragging out a rectangle, ellipse, diamond, triangle, text box or note.
public final class CreateSession {
    let editor: SketchEditor
    let start: CGPoint
    public let id: String
    let kind: ShapeKind

    public init(editor: SketchEditor, kind: ShapeKind, start: CGPoint) {
        self.editor = editor
        self.kind = kind
        self.start = editor.snapToGrid ? Snapping.grid(start, size: editor.gridSize) : start
        editor.beginChange()
        var shape = editor.newShape(kind, at: self.start, size: CGSize(width: 1, height: 1))
        id = shape.id
        shape.width = 1
        shape.height = 1
        editor.live { $0.append(shape) }
        editor.setSelection([shape.id])
    }

    public func update(_ point: CGPoint, square: Bool, fromCentre: Bool) {
        var p = editor.snapToGrid ? Snapping.grid(point, size: editor.gridSize) : point
        var d = p - start
        if square {
            let side = max(abs(d.x), abs(d.y))
            d = CGPoint(x: side * (d.x < 0 ? -1 : 1), y: side * (d.y < 0 ? -1 : 1))
            p = start + d
        }
        let rect: CGRect = fromCentre
            ? CGRect(x: start.x - abs(d.x), y: start.y - abs(d.y), width: abs(d.x) * 2, height: abs(d.y) * 2)
            : CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(d.x), height: abs(d.y))
        let id = id
        editor.live { shapes in
            if let i = shapes.firstIndex(where: { $0.id == id }) {
                shapes[i].frame = CGRect(origin: rect.origin, size: CGSize(width: max(1, rect.width), height: max(1, rect.height)))
            }
        }
    }

    /// Returns the new shape's id. A click without a drag makes a default-sized shape.
    @discardableResult
    public func end(zoom: CGFloat) -> String {
        let id = id
        let kind = kind
        let start = start
        editor.live { shapes in
            guard let i = shapes.firstIndex(where: { $0.id == id }) else { return }
            let tooSmall = shapes[i].width < 6 / zoom && shapes[i].height < 6 / zoom
            switch kind {
            case .note:
                shapes[i].frame = CGRect(x: start.x - 100, y: start.y - 100, width: 200, height: 200)
            case .text:
                shapes[i].autoSize = shapes[i].width < 24 ? true : false
            default:
                if tooSmall { shapes[i].frame = CGRect(x: start.x - 50, y: start.y - 50, width: 100, height: 100) }
            }
        }
        editor.endChange("Add Shape")
        return id
    }
}

/// Drawing an arrow or line, or dragging an existing arrow's end; ends attach to shapes
/// they're released over. ⌘ stops attaching; ⌥ attaches to the exact point.
public final class ArrowSession {
    let editor: SketchEditor
    public let id: String
    let movingEnd: Handle
    let fixedTarget: String?
    public private(set) var targetID: String?
    var created: Bool

    /// Starts a new arrow at `start`.
    public init(editor: SketchEditor, start: CGPoint, zoom: CGFloat, line: Bool, noBinding: Bool, exact: Bool) {
        self.editor = editor
        editor.beginChange()
        var style = editor.style
        if line {
            style.startArrowhead = .none
            style.endArrowhead = .none
        } else if style.endArrowhead == .none && style.startArrowhead == .none {
            style.endArrowhead = .arrow
        }
        if style.dash == .draw { style.dash = .solid }
        var arrow = Shape(kind: .arrow, frame: CGRect(origin: start, size: CGSize(width: 1, height: 1)), style: style)
        SketchEditor.setArrowEnds(&arrow, start: start, end: start)
        if !noBinding, let target = editor.bindingTarget(at: start, zoom: zoom, excluding: []) {
            arrow.startBinding = editor.binding(to: target, at: start, exact: exact)
        }
        id = arrow.id
        movingEnd = .arrowEnd
        fixedTarget = arrow.startBinding?.shapeID
        created = false
        editor.live { $0.append(arrow) }
        editor.setSelection([arrow.id])
    }

    /// Drags an end of an existing arrow.
    public init(editor: SketchEditor, arrowID: String, end: Handle) {
        self.editor = editor
        id = arrowID
        movingEnd = end
        created = true
        let arrow = editor.shape(arrowID)
        fixedTarget = end == .arrowEnd ? arrow?.startBinding?.shapeID : arrow?.endBinding?.shapeID
        editor.beginChange()
    }

    public func update(_ point: CGPoint, zoom: CGFloat, noBinding: Bool, exact: Bool) {
        created = true
        let target = noBinding ? nil : editor.bindingTarget(at: point, zoom: zoom, excluding: Set([id] + (fixedTarget.map { [$0] } ?? [])))
        targetID = target?.id
        let binding = target.map { editor.binding(to: $0, at: point, exact: exact) }
        let id = id, movingEnd = movingEnd
        let all = editor.lookup
        editor.live { shapes in
            guard let i = shapes.firstIndex(where: { $0.id == id }) else { return }
            var arrow = shapes[i]
            let layout = Arrows.layout(arrow, shapes: all)
            if movingEnd == .arrowEnd {
                arrow.endBinding = binding
                SketchEditor.setArrowEnds(&arrow, start: layout.start, end: point)
            } else {
                arrow.startBinding = binding
                SketchEditor.setArrowEnds(&arrow, start: point, end: layout.end)
            }
            shapes[i] = arrow
        }
    }

    /// Finishes; a new arrow that was never dragged is discarded.
    public func end() {
        targetID = nil
        if !created || (editor.shape(id).map { $0.width <= 1 && $0.height <= 1 } ?? true) {
            editor.cancelChange()
            editor.setSelection([])
            return
        }
        editor.endChange(movingEnd == .arrowEnd && fixedTarget == nil ? "Add Arrow" : "Move Arrow")
    }
}

/// Bending an arrow by dragging its middle handle.
public final class BendSession {
    let editor: SketchEditor
    let id: String

    public init(editor: SketchEditor, arrowID: String) {
        self.editor = editor
        id = arrowID
        editor.beginChange()
    }

    public func update(_ point: CGPoint, zoom: CGFloat) {
        guard let arrow = editor.shape(id) else { return }
        let layout = Arrows.layout(arrow, shapes: editor.lookup)
        let a = arrow.startBinding.flatMap { b in editor.shape(b.shapeID).map { Arrows.anchorPoint(b, $0) } } ?? layout.start
        let b = arrow.endBinding.flatMap { b in editor.shape(b.shapeID).map { Arrows.anchorPoint(b, $0) } } ?? layout.end
        let mid = a.lerp(to: b, 0.5)
        var bend = -(point - mid).dot((b - a).normalized.perpendicular)
        if abs(bend) < 8 / zoom { bend = 0 }
        let id = id
        editor.live { shapes in
            if let i = shapes.firstIndex(where: { $0.id == id }) {
                shapes[i].bend = bend == 0 ? nil : bend
                shapes[i].elbow = nil
            }
        }
    }

    public func end() { editor.endChange("Bend Arrow") }
}

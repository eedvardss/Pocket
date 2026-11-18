import CoreGraphics
import Foundation

public extension Shape {
    /// Maps the shape's local coordinates (origin at the unrotated frame's top-left) to page space.
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: x + width / 2, y: y + height / 2)
            .rotated(by: rotation)
            .translatedBy(x: -width / 2, y: -height / 2)
    }

    func toPage(_ local: CGPoint) -> CGPoint { local.applying(transform) }
    func toLocal(_ page: CGPoint) -> CGPoint { page.applying(transform.inverted()) }

    /// Effective stroke width, including the shape's scale (strokes thicken when shapes are scaled up).
    var strokeWidth: CGFloat {
        style.size.strokeWidth * (scale ?? 1)
    }

    var isFreehand: Bool { kind == .draw || kind == .highlight }
    var isGeo: Bool { [.rectangle, .ellipse, .diamond, .triangle].contains(kind) }
    var hasLabel: Bool { isGeo || kind == .arrow || kind == .note }
    var isFilled: Bool { style.fill != .none || kind == .note || kind == .image || kind == .text }
}

/// Geometry helpers that need no rendering context.
public enum ShapeGeometry {
    /// Closed outline of a geometric shape in local coordinates.
    public static func outline(_ shape: Shape) -> [CGPoint] {
        let w = shape.width, h = shape.height
        switch shape.kind {
        case .rectangle, .note, .image, .text:
            return [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        case .ellipse:
            return Geometry.ellipsePoints(in: CGRect(x: 0, y: 0, width: w, height: h), count: 64)
        case .diamond:
            return [CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: h / 2), CGPoint(x: w / 2, y: h), CGPoint(x: 0, y: h / 2)]
        case .triangle:
            return [CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        case .draw, .highlight:
            return (shape.points ?? []).map(\.point)
        case .arrow:
            return [shape.start ?? .zero, shape.end ?? .zero]
        }
    }

    /// The outline in page coordinates.
    public static func pageOutline(_ shape: Shape) -> [CGPoint] {
        let t = shape.transform
        return outline(shape).map { $0.applying(t) }
    }

    /// Axis-aligned page bounds of the shape's geometry (no stroke padding).
    public static func pageBounds(_ shape: Shape) -> CGRect {
        if shape.kind == .arrow || shape.isFreehand {
            let points = pageOutline(shape)
            var rect = CGRect.bounding(points)
            if rect.isNull { rect = CGRect(x: shape.x, y: shape.y, width: 0, height: 0) }
            if shape.kind == .arrow, let bend = shape.bend, bend != 0, let s = shape.start, let e = shape.end {
                let middle = shape.toPage(arcMiddle(start: s, end: e, bend: bend))
                rect = rect.union(CGRect(origin: middle, size: .zero))
            }
            return rect
        }
        return CGRect(x: 0, y: 0, width: shape.width, height: shape.height).applying(shape.transform)
    }

    /// Bounds used for culling and dirty rects: geometry plus stroke, jitter and arrowheads.
    public static func renderBounds(_ shape: Shape) -> CGRect {
        let padding = shape.strokeWidth * 2 + (shape.kind == .highlight ? 30 : 0) + (shape.kind == .arrow ? 24 : 4)
        return pageBounds(shape).insetBy(dx: -padding, dy: -padding)
    }

    /// The middle point of a curved arrow (tldraw: mid + per(unit(end-start)) * -bend).
    public static func arcMiddle(start: CGPoint, end: CGPoint, bend: CGFloat) -> CGPoint {
        let mid = start.lerp(to: end, 0.5)
        return mid + (end - start).normalized.perpendicular * -bend
    }

    // MARK: Hit-testing

    /// Whether a page point hits the shape. `tolerance` is in page units.
    public static func hits(_ shape: Shape, _ point: CGPoint, tolerance: CGFloat, arrowPath: [CGPoint]? = nil) -> Bool {
        let local = shape.toLocal(point)
        let pad = tolerance + shape.strokeWidth / 2
        switch shape.kind {
        case .draw, .highlight:
            let points = outline(shape)
            let width = shape.kind == .highlight ? shape.strokeWidth * 6 : shape.strokeWidth * 1.5
            if Geometry.distance(local, toPolyline: points) <= tolerance + width / 2 { return true }
            if shape.isClosed == true, shape.style.fill != .none { return Geometry.contains(points, local) }
            return false
        case .arrow:
            let path = arrowPath ?? outline(shape).map { shape.toPage($0) }
            return Geometry.distance(point, toPolyline: path) <= pad + 2
        case .text, .note, .image:
            return CGRect(x: 0, y: 0, width: shape.width, height: shape.height).insetBy(dx: -tolerance, dy: -tolerance).contains(local)
        case .rectangle, .ellipse, .diamond, .triangle:
            let polygon = outline(shape)
            let nearEdge = Geometry.distance(local, toPolyline: polygon, closed: true) <= pad
            if nearEdge { return true }
            // Filled shapes and shapes with a label are hit anywhere inside.
            if shape.style.fill != .none || !(shape.text ?? "").isEmpty {
                return Geometry.contains(polygon, local)
            }
            return false
        }
    }

    /// For hollow shapes: whether the point is inside (used as a fallback after edge hits).
    public static func containsInside(_ shape: Shape, _ point: CGPoint) -> Bool {
        guard shape.isGeo || shape.kind == .note || shape.kind == .image || shape.kind == .text else { return false }
        return Geometry.contains(outline(shape), shape.toLocal(point))
    }

    /// Whether a page-space segment crosses the shape (for erasing and marquee edges).
    public static func intersects(_ shape: Shape, segmentFrom a: CGPoint, to b: CGPoint, tolerance: CGFloat, arrowPath: [CGPoint]? = nil) -> Bool {
        if hits(shape, a, tolerance: tolerance, arrowPath: arrowPath) || hits(shape, b, tolerance: tolerance, arrowPath: arrowPath) {
            return true
        }
        let path: [CGPoint]
        let closed: Bool
        if shape.kind == .arrow {
            path = arrowPath ?? pageOutline(shape)
            closed = false
        } else if shape.isFreehand {
            path = pageOutline(shape)
            closed = false
        } else {
            path = pageOutline(shape)
            closed = true
        }
        guard path.count > 1 else { return false }
        let polyline = closed ? path + [path[0]] : path
        if Geometry.polylinesIntersect(polyline, [a, b]) { return true }
        // Sample along the segment for tolerance-wide hits.
        let length = a.distance(to: b)
        let steps = max(1, Int(length / max(1, tolerance)))
        for step in 0...steps {
            let p = a.lerp(to: b, CGFloat(step) / CGFloat(steps))
            if Geometry.distance(p, toPolyline: polyline) <= tolerance + shape.strokeWidth / 2 { return true }
        }
        return false
    }

    /// Marquee selection: fully contained, or any brush edge crossing the shape (tldraw's rule).
    public static func isSelected(by brush: CGRect, _ shape: Shape, contain: Bool, arrowPath: [CGPoint]? = nil) -> Bool {
        let bounds = pageBounds(shape)
        if brush.contains(bounds) { return true }
        if contain || !brush.intersects(bounds) { return false }
        let corners = brush.corners
        for i in 0..<4 where intersects(shape, segmentFrom: corners[i], to: corners[(i + 1) % 4], tolerance: 0, arrowPath: arrowPath) {
            return true
        }
        // The brush may sit inside a freehand stroke's bounds without crossing it.
        if shape.isFreehand || shape.kind == .arrow {
            let points = arrowPath ?? pageOutline(shape)
            return points.contains { brush.contains($0) }
        }
        return false
    }

    // MARK: Snapping

    /// Points other shapes snap to: corners and centre of the page bounds.
    public static func snapPoints(_ shape: Shape) -> [CGPoint] {
        let b = pageBounds(shape)
        return b.corners + [b.center]
    }
}

import CoreGraphics
import Foundation

// Small vector helpers used throughout the canvas. CGPoint doubles as a 2D vector.

extension CGPoint {
    @inlinable static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    @inlinable static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    @inlinable static func * (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    @inlinable static func / (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x / s, y: a.y / s) }
    @inlinable static prefix func - (a: CGPoint) -> CGPoint { CGPoint(x: -a.x, y: -a.y) }

    @inlinable var length: CGFloat { (x * x + y * y).squareRoot() }
    @inlinable var lengthSquared: CGFloat { x * x + y * y }
    @inlinable func distance(to other: CGPoint) -> CGFloat { (self - other).length }
    @inlinable func distanceSquared(to other: CGPoint) -> CGFloat { (self - other).lengthSquared }
    @inlinable func dot(_ other: CGPoint) -> CGFloat { x * other.x + y * other.y }
    @inlinable func cross(_ other: CGPoint) -> CGFloat { x * other.y - y * other.x }

    /// Unit vector, or zero for a zero-length vector.
    @inlinable var normalized: CGPoint {
        let l = length
        return l > 0 ? self / l : .zero
    }

    /// Perpendicular (rotated 90° counter-clockwise in a y-down space).
    @inlinable var perpendicular: CGPoint { CGPoint(x: y, y: -x) }

    @inlinable func lerp(to other: CGPoint, _ t: CGFloat) -> CGPoint { self + (other - self) * t }

    /// Rotates around `center` by `angle` radians.
    @inlinable func rotated(by angle: CGFloat, around center: CGPoint = .zero) -> CGPoint {
        guard angle != 0 else { return self }
        let s = sin(angle), c = cos(angle)
        let d = self - center
        return CGPoint(x: center.x + d.x * c - d.y * s, y: center.y + d.x * s + d.y * c)
    }

    @inlinable var angle: CGFloat { atan2(y, x) }
}

extension CGRect {
    @inlinable var center: CGPoint { CGPoint(x: midX, y: midY) }

    /// The smallest rect containing all points, or `.null` for none.
    static func bounding(_ points: some Sequence<CGPoint>) -> CGRect {
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for p in points {
            minX = min(minX, p.x); minY = min(minY, p.y)
            maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }
        guard minX.isFinite else { return .null }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var corners: [CGPoint] {
        [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }

    /// Normalises negative sizes, so a rect dragged up-left still has a positive size.
    var standardizedNonEmpty: CGRect { standardized }
}

enum Geometry {
    /// Distance from `p` to the segment a–b.
    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let ab = b - a
        let lengthSquared = ab.lengthSquared
        guard lengthSquared > 0 else { return p.distance(to: a) }
        let t = min(1, max(0, (p - a).dot(ab) / lengthSquared))
        return p.distance(to: a + ab * t)
    }

    /// Closest point to `p` on the segment a–b.
    static func closestPoint(_ p: CGPoint, onSegment a: CGPoint, _ b: CGPoint) -> CGPoint {
        let ab = b - a
        let lengthSquared = ab.lengthSquared
        guard lengthSquared > 0 else { return a }
        let t = min(1, max(0, (p - a).dot(ab) / lengthSquared))
        return a + ab * t
    }

    /// Distance from `p` to an open or closed polyline.
    static func distance(_ p: CGPoint, toPolyline points: [CGPoint], closed: Bool = false) -> CGFloat {
        guard let first = points.first else { return .infinity }
        guard points.count > 1 else { return p.distance(to: first) }
        var best = CGFloat.infinity
        for i in 1..<points.count {
            best = min(best, distance(p, toSegment: points[i - 1], points[i]))
        }
        if closed { best = min(best, distance(p, toSegment: points[points.count - 1], first)) }
        return best
    }

    /// Even–odd point-in-polygon test.
    static func contains(_ polygon: [CGPoint], _ p: CGPoint) -> Bool {
        guard polygon.count > 2 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    /// Intersection of segments a1–a2 and b1–b2, if any.
    static func intersection(_ a1: CGPoint, _ a2: CGPoint, _ b1: CGPoint, _ b2: CGPoint) -> CGPoint? {
        let r = a2 - a1, s = b2 - b1
        let denominator = r.cross(s)
        guard abs(denominator) > 1e-12 else { return nil }
        let t = (b1 - a1).cross(s) / denominator
        let u = (b1 - a1).cross(r) / denominator
        guard (0...1).contains(t), (0...1).contains(u) else { return nil }
        return a1 + r * t
    }

    /// Whether two polylines (or a polyline and a polygon) cross.
    static func polylinesIntersect(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        guard a.count > 1, b.count > 1 else { return false }
        for i in 1..<a.count {
            for j in 1..<b.count where intersection(a[i - 1], a[i], b[j - 1], b[j]) != nil {
                return true
            }
        }
        return false
    }

    /// Points on an ellipse inscribed in `rect`.
    static func ellipsePoints(in rect: CGRect, count: Int = 64) -> [CGPoint] {
        (0..<count).map { i in
            let t = CGFloat(i) / CGFloat(count) * 2 * .pi
            return CGPoint(x: rect.midX + cos(t) * rect.width / 2, y: rect.midY + sin(t) * rect.height / 2)
        }
    }

    /// Circle through three points, or nil when they're (nearly) collinear.
    static func circle(through a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> (center: CGPoint, radius: CGFloat)? {
        let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        guard abs(d) > 1e-9 else { return nil }
        let a2 = a.lengthSquared, b2 = b.lengthSquared, c2 = c.lengthSquared
        let center = CGPoint(
            x: (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d,
            y: (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d
        )
        return (center, center.distance(to: a))
    }

    /// Angle snapped to the nearest multiple of `step` radians.
    static func snapAngle(_ angle: CGFloat, step: CGFloat = .pi / 12) -> CGFloat {
        (angle / step).rounded() * step
    }
}

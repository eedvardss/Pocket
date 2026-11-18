import CoreGraphics
import Foundation

/// The resolved, page-space geometry of an arrow: where its ends really are
/// (after following bound shapes), the body path, and the arrowheads.
public struct ArrowLayout {
    public var start: CGPoint
    public var end: CGPoint
    /// Body path (no arrowheads), in page coordinates.
    public var body: CGPath
    /// The body sampled as a polyline, for hit-testing and dashes.
    public var polyline: [CGPoint]
    /// Point on the body where the label and the bend handle sit.
    public var middle: CGPoint
    public var startHead: Arrowheads.Head?
    public var endHead: Arrowheads.Head?
}

public enum Arrows {
    /// Distance a bound end stays outside its target (tldraw: BOUND_ARROW_OFFSET).
    static let boundOffset: CGFloat = 10
    static let minimumLength: CGFloat = 10

    public static func layout(_ arrow: Shape, shapes: [String: Shape]) -> ArrowLayout {
        let freeStart = arrow.toPage(arrow.start ?? .zero)
        let freeEnd = arrow.toPage(arrow.end ?? CGPoint(x: arrow.width, y: arrow.height))
        let startTarget = arrow.startBinding.flatMap { b in shapes[b.shapeID].map { (b, $0) } }
        let endTarget = arrow.endBinding.flatMap { b in shapes[b.shapeID].map { (b, $0) } }

        // Where each end aims: the anchor (precise) or the target's centre.
        let aimStart = startTarget.map { anchorPoint($0.0, $0.1) } ?? freeStart
        let aimEnd = endTarget.map { anchorPoint($0.0, $0.1) } ?? freeEnd
        let sw = arrow.strokeWidth

        if arrow.elbow == true {
            return elbowLayout(arrow, aimStart, aimEnd, startTarget, endTarget)
        }
        let bend = arrow.bend ?? 0
        if abs(bend) >= 8 * (arrow.scale ?? 1), let arc = arcLayout(arrow, aimStart, aimEnd, bend, startTarget, endTarget) {
            return arc
        }

        // Straight: clip each bound end to its target's outline, then step back by the gap.
        var start = aimStart, end = aimEnd
        if let (binding, target) = startTarget, binding.isExact != true {
            start = clip(from: aimEnd, to: aimStart, target: target) ?? aimStart
        }
        if let (binding, target) = endTarget, binding.isExact != true {
            end = clip(from: aimStart, to: aimEnd, target: target) ?? aimEnd
        }
        let direction = (end - start).normalized
        let startOffset = offset(for: arrow.style.startArrowhead, binding: startTarget, arrowStroke: sw)
        let endOffset = offset(for: arrow.style.endArrowhead, binding: endTarget, arrowStroke: sw)
        if start.distance(to: end) - startOffset - endOffset > minimumLength {
            start = start + direction * startOffset
            end = end - direction * endOffset
        }

        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)
        let polyline = [start, end]
        return ArrowLayout(
            start: start, end: end, body: path, polyline: polyline, middle: start.lerp(to: end, 0.5),
            startHead: Arrowheads.head(arrow.style.startArrowhead, tip: start, from: end, bodyLength: start.distance(to: end), strokeWidth: sw),
            endHead: Arrowheads.head(arrow.style.endArrowhead, tip: end, from: start, bodyLength: start.distance(to: end), strokeWidth: sw)
        )
    }

    /// The point an end aims at on its target.
    static func anchorPoint(_ binding: ArrowBinding, _ target: Shape) -> CGPoint {
        guard binding.isPrecise else { return target.center }
        let anchor = CGPoint(x: min(0.999, max(0.001, binding.anchor.x)), y: min(0.999, max(0.001, binding.anchor.y)))
        return target.toPage(CGPoint(x: anchor.x * target.width, y: anchor.y * target.height))
    }

    /// Gap between a bound end and its target: only ends with an arrowhead stand off.
    static func offset(for head: Arrowhead, binding: (ArrowBinding, Shape)?, arrowStroke: CGFloat) -> CGFloat {
        guard let (b, target) = binding, b.isExact != true else { return 0 }
        let strokes = arrowStroke / 2 + target.strokeWidth / 2
        return head == .none ? strokes : boundOffset + strokes
    }

    /// Where the segment from `outside` to `inside` first meets the target's outline.
    static func clip(from outside: CGPoint, to inside: CGPoint, target: Shape) -> CGPoint? {
        let outline = ShapeGeometry.pageOutline(target.kind == .draw ? boxOnly(target) : target)
        guard outline.count > 2 else { return nil }
        var best: CGPoint?
        var bestDistance = CGFloat.infinity
        for i in 0..<outline.count {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            if let hit = Geometry.intersection(outside, inside, a, b) {
                let d = hit.distanceSquared(to: outside)
                if d < bestDistance { bestDistance = d; best = hit }
            }
        }
        return best
    }

    private static func boxOnly(_ shape: Shape) -> Shape {
        var box = shape
        box.kind = .rectangle
        return box
    }

    // MARK: Arcs

    private static func arcLayout(_ arrow: Shape, _ a: CGPoint, _ b: CGPoint, _ bend: CGFloat,
                                  _ startTarget: (ArrowBinding, Shape)?, _ endTarget: (ArrowBinding, Shape)?) -> ArrowLayout? {
        let middle = ShapeGeometry.arcMiddle(start: a, end: b, bend: bend)
        guard let circle = Geometry.circle(through: a, middle, b) else { return nil }
        let sw = arrow.strokeWidth

        var startAngle = (a - circle.center).angle
        var endAngle = (b - circle.center).angle
        let middleAngle = (middle - circle.center).angle
        // Direction of travel from start to end that passes through the middle.
        let increasing = normalizedAngle(middleAngle - startAngle) < normalizedAngle(endAngle - startAngle)
        let sign: CGFloat = increasing ? 1 : -1
        let sweep = increasing ? normalizedAngle(endAngle - startAngle) : normalizedAngle(startAngle - endAngle)

        // Walk along the arc to where it leaves each bound target.
        func pointAt(_ angle: CGFloat) -> CGPoint {
            circle.center + CGPoint(x: cos(angle), y: sin(angle)) * circle.radius
        }
        let steps = 96
        if let (binding, target) = startTarget, binding.isExact != true {
            let outline = ShapeGeometry.pageOutline(target)
            for i in 0...steps {
                let angle = startAngle + sign * sweep * CGFloat(i) / CGFloat(steps)
                if !Geometry.contains(outline, pointAt(angle)) { startAngle = angle; break }
            }
        }
        if let (binding, target) = endTarget, binding.isExact != true {
            let outline = ShapeGeometry.pageOutline(target)
            for i in 0...steps {
                let angle = endAngle - sign * sweep * CGFloat(i) / CGFloat(steps)
                if !Geometry.contains(outline, pointAt(angle)) { endAngle = angle; break }
            }
        }
        // Step back along the arc by the gap, as an angle.
        let startGap = offset(for: arrow.style.startArrowhead, binding: startTarget, arrowStroke: sw) / circle.radius
        let endGap = offset(for: arrow.style.endArrowhead, binding: endTarget, arrowStroke: sw) / circle.radius
        let remaining = sign * (endAngle - startAngle)
        if normalizedAngle(remaining) * circle.radius - (startGap + endGap) * circle.radius > minimumLength {
            startAngle += sign * startGap
            endAngle -= sign * endGap
        }

        let path = CGMutablePath()
        // In a y-down page space, increasing angles run clockwise on screen; CGPath's flag is in math terms.
        path.addArc(center: circle.center, radius: circle.radius, startAngle: startAngle, endAngle: endAngle, clockwise: !increasing)
        let span = increasing ? normalizedAngle(endAngle - startAngle) : normalizedAngle(startAngle - endAngle)
        let samples = max(8, Int(span * circle.radius / 6))
        let polyline = (0...samples).map { pointAt(startAngle + sign * span * CGFloat($0) / CGFloat(samples)) }
        let start = polyline.first!, end = polyline.last!
        let length = span * circle.radius
        return ArrowLayout(
            start: start, end: end, body: path, polyline: polyline,
            middle: pointAt(startAngle + sign * span / 2),
            startHead: Arrowheads.head(arrow.style.startArrowhead, tip: start, from: polyline[min(1, polyline.count - 1)], bodyLength: length, strokeWidth: sw),
            endHead: Arrowheads.head(arrow.style.endArrowhead, tip: end, from: polyline[max(0, polyline.count - 2)], bodyLength: length, strokeWidth: sw)
        )
    }

    static func normalizedAngle(_ angle: CGFloat) -> CGFloat {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a < 0 { a += 2 * .pi }
        return a
    }

    // MARK: Elbows

    private static func elbowLayout(_ arrow: Shape, _ aimA: CGPoint, _ aimB: CGPoint,
                                    _ startTarget: (ArrowBinding, Shape)?, _ endTarget: (ArrowBinding, Shape)?) -> ArrowLayout {
        let sw = arrow.strokeWidth
        // Each bound end leaves from the side of its target that faces the other end.
        func exit(_ aim: CGPoint, toward other: CGPoint, _ target: (ArrowBinding, Shape)?, head: Arrowhead) -> (CGPoint, CGPoint) {
            guard let (binding, shape) = target else {
                let d = other - aim
                return (aim, abs(d.x) >= abs(d.y) ? CGPoint(x: d.x >= 0 ? 1 : -1, y: 0) : CGPoint(x: 0, y: d.y >= 0 ? 1 : -1))
            }
            let bounds = ShapeGeometry.pageBounds(shape)
            let gap = offset(for: head, binding: (binding, shape), arrowStroke: sw)
            let d = other - bounds.center
            let horizontal = abs(d.x) / max(1, bounds.width) >= abs(d.y) / max(1, bounds.height)
            if horizontal {
                let x = d.x >= 0 ? bounds.maxX + gap : bounds.minX - gap
                return (CGPoint(x: x, y: min(bounds.maxY, max(bounds.minY, aim.y))), CGPoint(x: d.x >= 0 ? 1 : -1, y: 0))
            }
            let y = d.y >= 0 ? bounds.maxY + gap : bounds.minY - gap
            return (CGPoint(x: min(bounds.maxX, max(bounds.minX, aim.x)), y: y), CGPoint(x: 0, y: d.y >= 0 ? 1 : -1))
        }
        let (a, da) = exit(aimA, toward: aimB, startTarget, head: arrow.style.startArrowhead)
        let (b, db) = exit(aimB, toward: aimA, endTarget, head: arrow.style.endArrowhead)

        var points = [a]
        if da.x != 0 && db.x != 0 {
            let midX = (a.x + b.x) / 2
            points += [CGPoint(x: midX, y: a.y), CGPoint(x: midX, y: b.y)]
        } else if da.y != 0 && db.y != 0 {
            let midY = (a.y + b.y) / 2
            points += [CGPoint(x: a.x, y: midY), CGPoint(x: b.x, y: midY)]
        } else if da.x != 0 {
            points.append(CGPoint(x: b.x, y: a.y))
        } else {
            points.append(CGPoint(x: a.x, y: b.y))
        }
        points.append(b)
        // Drop zero-length legs.
        points = points.enumerated().filter { $0.offset == 0 || $0.element.distance(to: points[$0.offset - 1]) > 0.01 }.map(\.element)

        let path = CGMutablePath()
        path.addLines(between: points)
        let middleIndex = points.count / 2
        let middle = points.count >= 2 ? points[middleIndex - 1].lerp(to: points[middleIndex], 0.5) : a
        let first = points.count > 1 ? points[1] : b
        let last = points.count > 1 ? points[points.count - 2] : a
        return ArrowLayout(
            start: a, end: b, body: path, polyline: points, middle: middle,
            startHead: Arrowheads.head(arrow.style.startArrowhead, tip: a, from: first, bodyLength: a.distance(to: first) * 2, strokeWidth: sw),
            endHead: Arrowheads.head(arrow.style.endArrowhead, tip: b, from: last, bodyLength: b.distance(to: last) * 2, strokeWidth: sw)
        )
    }
}

/// Arrowhead geometry (tldraw arrowheads.ts).
public enum Arrowheads {
    public struct Head {
        public var path: CGPath
        /// Filled heads (triangle, dot, diamond) are filled; open ones are stroked.
        public var isFilled: Bool
    }

    public static func head(_ type: Arrowhead, tip: CGPoint, from previous: CGPoint, bodyLength: CGFloat, strokeWidth sw: CGFloat) -> Head? {
        guard type != .none else { return nil }
        let direction = (tip - previous).normalized
        guard direction != .zero else { return nil }
        let length = min(3 * sw + 6, max(sw + 4, bodyLength / 5))
        let back = tip - direction * length
        let path = CGMutablePath()
        switch type {
        case .none:
            return nil
        case .arrow:
            path.move(to: back.rotated(by: .pi / 6, around: tip))
            path.addLine(to: tip)
            path.addLine(to: back.rotated(by: -.pi / 6, around: tip))
            return Head(path: path, isFilled: false)
        case .triangle:
            path.move(to: back.rotated(by: .pi / 6, around: tip))
            path.addLine(to: tip)
            path.addLine(to: back.rotated(by: -.pi / 6, around: tip))
            path.closeSubpath()
            return Head(path: path, isFilled: true)
        case .dot:
            let center = tip.lerp(to: back, 0.45)
            let radius = center.distance(to: tip)
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            return Head(path: path, isFilled: true)
        case .bar:
            let half = length / 2
            let normal = direction.perpendicular
            path.move(to: tip + normal * half)
            path.addLine(to: tip - normal * half)
            return Head(path: path, isFilled: false)
        case .diamond:
            let mid = tip.lerp(to: back, 0.5)
            let normal = direction.perpendicular * (length * 0.35)
            path.move(to: tip)
            path.addLine(to: mid + normal)
            path.addLine(to: back)
            path.addLine(to: mid - normal)
            path.closeSubpath()
            return Head(path: path, isFilled: true)
        }
    }
}

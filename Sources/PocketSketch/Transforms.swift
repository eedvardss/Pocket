import CoreGraphics
import Foundation

/// Resizing, flipping and rotating shapes.
public enum Transforms {
    /// Scales a shape about `anchor` (page space) by `sx`, `sy` in a frame rotated by `axis`.
    /// Negative factors flip. Freehand strokes, text and notes also scale their stroke/font,
    /// so a stroke made bigger gets thicker (a top user request).
    public static func scale(_ shape: inout Shape, anchor: CGPoint, sx: CGFloat, sy: CGFloat, axis: CGFloat = 0) {
        func map(_ p: CGPoint) -> CGPoint {
            let d = (p - anchor).rotated(by: -axis)
            return anchor + CGPoint(x: d.x * sx, y: d.y * sy).rotated(by: axis)
        }
        let uniform = (abs(sx) * abs(sy)).squareRoot()

        if shape.kind == .arrow {
            let start = shape.toPage(shape.start ?? .zero)
            let end = shape.toPage(shape.end ?? .zero)
            let newStart = shape.startBinding == nil ? map(start) : start
            let newEnd = shape.endBinding == nil ? map(end) : end
            if let bend = shape.bend {
                shape.bend = bend * uniform * (sx * sy < 0 ? -1 : 1)
            }
            SketchEditor.setArrowEnds(&shape, start: newStart, end: newEnd)
            return
        }

        let center = map(shape.center)
        // How the shape's own axes relate to the scaling axes.
        let relative = shape.rotation - axis
        let aligned = abs(sin(relative * 2)) < 0.001
        var localSX = abs(sx), localSY = abs(sy)
        if aligned {
            if abs(sin(relative)) > 0.5 { swap(&localSX, &localSY) }
        } else {
            localSX = uniform
            localSY = uniform
        }
        var width = shape.width * localSX
        var height = shape.height * localSY

        switch shape.kind {
        case .draw, .highlight:
            let flipX = (aligned ? (abs(sin(relative)) > 0.5 ? sy : sx) : 1) < 0
            let flipY = (aligned ? (abs(sin(relative)) > 0.5 ? sx : sy) : 1) < 0
            shape.points = shape.points?.map { point in
                var x = point.x * localSX, y = point.y * localSY
                if flipX { x = width - x }
                if flipY { y = height - y }
                return StrokePoint(x: x, y: y, pressure: point.pressure)
            }
            shape.scale = (shape.scale ?? 1) * uniform
        case .text:
            shape.scale = (shape.scale ?? 1) * uniform
            if shape.autoSize == false { width = shape.width * localSX }
        case .note:
            shape.scale = (shape.scale ?? 1) * uniform
            width = shape.width * uniform
            height = shape.height * uniform
        default:
            break
        }
        width = max(1, width)
        height = max(1, height)
        shape.width = width
        shape.height = height
        shape.x = center.x - width / 2
        shape.y = center.y - height / 2
    }

    /// Rotates a shape about `center` by `angle` radians.
    public static func rotate(_ shape: inout Shape, around center: CGPoint, by angle: CGFloat) {
        if shape.kind == .arrow {
            let start = shape.toPage(shape.start ?? .zero)
            let end = shape.toPage(shape.end ?? .zero)
            SketchEditor.setArrowEnds(
                &shape,
                start: shape.startBinding == nil ? start.rotated(by: angle, around: center) : start,
                end: shape.endBinding == nil ? end.rotated(by: angle, around: center) : end
            )
            return
        }
        let newCenter = shape.center.rotated(by: angle, around: center)
        shape.x = newCenter.x - shape.width / 2
        shape.y = newCenter.y - shape.height / 2
        shape.rotation = normalizedRotation(shape.rotation + angle)
    }

    static func normalizedRotation(_ angle: CGFloat) -> CGFloat {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a < 0 { a += 2 * .pi }
        if abs(a - 2 * .pi) < 1e-9 { a = 0 }
        return a
    }
}

public extension Transforms {
    /// Flipping is scaling by -1 about the selection's centre.
    static func scale(_ shape: inout Shape, from box: CGRect, to _: CGRect, sx: CGFloat, sy: CGFloat) {
        scale(&shape, anchor: box.center, sx: sx, sy: sy)
    }
}

/// Alignment snapping while moving: edges and centres of the moving selection snap to
/// edges and centres of other shapes within a screen-constant threshold.
public enum Snapping {
    public struct Guide: Equatable {
        public var from: CGPoint
        public var to: CGPoint
    }

    public struct Result {
        public var delta: CGPoint
        public var guides: [Guide]
    }

    public static func snap(moving: CGRect, against others: [CGRect], threshold: CGFloat) -> Result {
        let xs = [moving.minX, moving.midX, moving.maxX]
        let ys = [moving.minY, moving.midY, moving.maxY]
        var bestX: (distance: CGFloat, delta: CGFloat)?
        var bestY: (distance: CGFloat, delta: CGFloat)?
        for other in others {
            for target in [other.minX, other.midX, other.maxX] {
                for value in xs {
                    let d = target - value
                    if abs(d) <= threshold, abs(d) < (bestX?.distance ?? .infinity) { bestX = (abs(d), d) }
                }
            }
            for target in [other.minY, other.midY, other.maxY] {
                for value in ys {
                    let d = target - value
                    if abs(d) <= threshold, abs(d) < (bestY?.distance ?? .infinity) { bestY = (abs(d), d) }
                }
            }
        }
        let delta = CGPoint(x: bestX?.delta ?? 0, y: bestY?.delta ?? 0)
        let snapped = moving.offsetBy(dx: delta.x, dy: delta.y)

        // Guides: every aligned edge/centre after snapping, spanning both boxes.
        var guides: [Guide] = []
        let epsilon: CGFloat = 0.01
        for other in others {
            if bestX != nil {
                for value in [snapped.minX, snapped.midX, snapped.maxX] where [other.minX, other.midX, other.maxX].contains(where: { abs($0 - value) < epsilon }) {
                    guides.append(Guide(from: CGPoint(x: value, y: min(snapped.minY, other.minY)), to: CGPoint(x: value, y: max(snapped.maxY, other.maxY))))
                }
            }
            if bestY != nil {
                for value in [snapped.minY, snapped.midY, snapped.maxY] where [other.minY, other.midY, other.maxY].contains(where: { abs($0 - value) < epsilon }) {
                    guides.append(Guide(from: CGPoint(x: min(snapped.minX, other.minX), y: value), to: CGPoint(x: max(snapped.maxX, other.maxX), y: value)))
                }
            }
        }
        return Result(delta: delta, guides: guides)
    }

    /// Snaps a point to the nearest grid intersection.
    public static func grid(_ point: CGPoint, size: CGFloat) -> CGPoint {
        CGPoint(x: (point.x / size).rounded() * size, y: (point.y / size).rounded() * size)
    }
}

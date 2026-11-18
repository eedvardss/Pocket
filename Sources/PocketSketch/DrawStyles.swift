import CoreGraphics
import Foundation

// MARK: - Dash maths

/// tldraw's getPerfectDashProps: dash counts that fit each run exactly.
public enum Dashes {
    public struct Pattern { public var dash: CGFloat; public var gap: CGFloat; public var phase: CGFloat }

    public static func pattern(style: SketchDash, length totalLength: CGFloat, strokeWidth sw: CGFloat, closed: Bool) -> Pattern? {
        guard style == .dashed || style == .dotted, totalLength > 0 else { return nil }
        var length = totalLength
        let ratio: CGFloat = style == .dashed ? 1 : 100
        var dash: CGFloat = style == .dashed ? min(sw * 2, length / 4) : sw / 100
        var offset: CGFloat = 0
        if !closed {
            // Outset both ends so each run starts and ends with a dash.
            length += dash
            offset += dash / 2
        }
        var count = floor(length / dash / (2 * ratio))
        if !(count >= 1) { count = 1 }
        var gap: CGFloat
        if count < 3 && style == .dashed {
            if length / sw < 4 {
                dash = length
                gap = 0
            } else {
                dash = length / 3
                gap = length / 3
            }
        } else {
            dash = length / count / (2 * ratio)
            if closed {
                offset = dash / 2
                gap = (length - count * dash) / count
            } else {
                gap = (length - count * dash) / max(1, count - 1)
            }
        }
        // tldraw's stroke-dashoffset and CGContext's phase mean the same thing.
        return Pattern(dash: max(0.001, dash), gap: max(0, gap), phase: offset)
    }
}

// MARK: - Hand-drawn outlines

/// tldraw's "draw" style for geometric shapes: corners jittered by up to a third of the
/// stroke width and softly rounded, drawn in two passes. Seeded by shape id so it's stable.
public enum SketchyPath {
    public static func polygon(_ vertices: [CGPoint], seed: String, offset: CGFloat, roundness baseRoundness: CGFloat, passes: Int) -> CGPath {
        let path = CGMutablePath()
        let n = vertices.count
        guard n >= 3 else { return path }

        // Per-vertex rounding and jitter limits (computed once from the clean outline).
        var roundness = [CGFloat](repeating: 0, count: n)
        var limits = [CGFloat](repeating: 0, count: n)
        for i in 0..<n {
            let previous = vertices[(i - 1 + n) % n], current = vertices[i], next = vertices[(i + 1) % n]
            let incoming = (current - previous).normalized, outgoing = (next - current).normalized
            let turn = acos(max(-1, min(1, incoming.dot(outgoing))))
            let r = turn <= .pi / 2 ? baseRoundness : baseRoundness * max(0, 1 - (turn - .pi / 2) / (.pi / 2))
            roundness[i] = r
            let shortest = min(previous.distance(to: current), current.distance(to: next))
            limits[i] = max(0, min(offset, (shortest - 2 * r) / 4))
        }

        for pass in 0..<passes {
            var random = SeededRandom(seed + String(pass))
            let jittered: [CGPoint] = (0..<n).map { i in
                let direction = CGPoint(x: random.signed(), y: random.signed()).normalized
                let magnitude = CGFloat(abs(random.signed())).squareRoot() * limits[i]
                return vertices[i] + direction * magnitude
            }
            for i in 0..<n {
                let previous = jittered[(i - 1 + n) % n], current = jittered[i], next = jittered[(i + 1) % n]
                let before = min(roundness[i], previous.distance(to: current) / 4)
                let after = min(roundness[i], current.distance(to: next) / 4)
                let entry = current - (current - previous).normalized * before
                let exit = current + (next - current).normalized * after
                if i == 0 { path.move(to: exit) } else {
                    path.addLine(to: entry)
                    path.addQuadCurve(to: exit, control: current)
                }
            }
            // Close through the first corner.
            let first = jittered[0], last = jittered[n - 1], second = jittered[1]
            let before = min(roundness[0], last.distance(to: first) / 4)
            path.addLine(to: first - (first - last).normalized * before)
            path.addQuadCurve(to: first + (second - first).normalized * min(roundness[0], first.distance(to: second) / 4), control: first)
            path.closeSubpath()
        }
        return path
    }

    public static func ellipse(in rect: CGRect, seed: String, offset: CGFloat, passes: Int) -> CGPath {
        let path = CGMutablePath()
        let k: CGFloat = 0.5522847498
        let cx = rect.midX, cy = rect.midY, rx = rect.width / 2, ry = rect.height / 2
        let limit = max(0, min(offset, min(rx, ry) / 4))
        // Four cubic quarter-arcs.
        let quarters: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: cx + rx, y: cy - ry * k), CGPoint(x: cx + rx * k, y: cy - ry), CGPoint(x: cx, y: cy - ry)),
            (CGPoint(x: cx - rx * k, y: cy - ry), CGPoint(x: cx - rx, y: cy - ry * k), CGPoint(x: cx - rx, y: cy)),
            (CGPoint(x: cx - rx, y: cy + ry * k), CGPoint(x: cx - rx * k, y: cy + ry), CGPoint(x: cx, y: cy + ry)),
            (CGPoint(x: cx + rx * k, y: cy + ry), CGPoint(x: cx + rx, y: cy + ry * k), CGPoint(x: cx + rx, y: cy)),
        ]
        for pass in 0..<passes {
            var random = SeededRandom(seed + String(pass))
            func jitter() -> CGPoint {
                CGPoint(x: random.signed(), y: random.signed()).normalized * (CGFloat(abs(random.signed())).squareRoot() * limit)
            }
            let startOffset = jitter()
            path.move(to: CGPoint(x: cx + rx, y: cy) + startOffset)
            for (index, quarter) in quarters.enumerated() {
                // The last segment closes back onto the start's offset, like tldraw's close command.
                let o = index == quarters.count - 1 ? startOffset : jitter()
                path.addCurve(to: quarter.2 + o, control1: quarter.0 + o, control2: quarter.1 + o)
            }
            path.closeSubpath()
        }
        return path
    }
}

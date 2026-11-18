// A Swift port of perfect-freehand 1.2.3 by Steve Ruiz (MIT License),
// https://github.com/steveruizok/perfect-freehand — the stroke engine behind
// tldraw and Excalidraw. Ported line for line so strokes look identical.
//
// MIT License — Copyright (c) 2021 Stephen Ruiz Ltd.
// Permission is hereby granted, free of charge, to any person obtaining a copy of
// this software and associated documentation files, to deal in the Software
// without restriction, subject to including this notice in all copies.
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import CoreGraphics
import Foundation

public struct FreehandOptions: Sendable {
    /// Base diameter of the stroke.
    public var size: CGFloat = 16
    /// How much pressure thins the stroke (0 = constant width).
    public var thinning: CGFloat = 0.5
    /// How much to soften the outline's edges.
    public var smoothing: CGFloat = 0.5
    /// How much to lag behind the pointer to smooth jitter (0…1).
    public var streamline: CGFloat = 0.5
    /// Derive pressure from speed (for mice and trackpads).
    public var simulatePressure = true
    public var easing: @Sendable (CGFloat) -> CGFloat = { $0 }
    public var capStart = true
    public var capEnd = true
    /// Taper length in points; 0 = none.
    public var taperStart: CGFloat = 0
    public var taperEnd: CGFloat = 0
    public var taperStartEasing: @Sendable (CGFloat) -> CGFloat = { $0 * (2 - $0) }
    public var taperEndEasing: @Sendable (CGFloat) -> CGFloat = { t in let u = t - 1; return u * u * u + 1 }
    /// Whether the stroke is finished (the true last point is used).
    public var isComplete = false

    public init() {}
}

public enum Freehand {
    static let rateOfPressureChange: CGFloat = 0.275
    static let fixedPi: CGFloat = .pi + 0.0001
    static let startCapSegments: CGFloat = 13
    static let endCapSegments: CGFloat = 29
    static let cornerCapSegments: CGFloat = 13
    static let endNoiseThreshold: CGFloat = 3
    static let minStreamlineT: CGFloat = 0.15
    static let streamlineTRange: CGFloat = 0.85
    static let minRadius: CGFloat = 0.01
    static let defaultFirstPressure: CGFloat = 0.25
    static let defaultPressure: CGFloat = 0.5

    public struct Point: Equatable {
        public var point: CGPoint
        public var pressure: CGFloat
        /// Unit vector from this point back to the previous one.
        public var vector: CGPoint
        public var distance: CGFloat
        public var runningLength: CGFloat
    }

    /// The outline polygon of a stroke, ready to fill.
    public static func outline(_ input: [StrokePoint], _ options: FreehandOptions) -> [CGPoint] {
        outlinePoints(strokePoints(input, options), options)
    }

    // MARK: getStrokePoints

    /// Streamlined points with pressure, direction and running length.
    public static func strokePoints(_ input: [StrokePoint], _ options: FreehandOptions) -> [Point] {
        guard !input.isEmpty else { return [] }
        let t = minStreamlineT + (1 - options.streamline) * streamlineTRange
        let size = options.size

        var pts: [(CGPoint, CGFloat?)] = input.map { (CGPoint(x: $0.x, y: $0.y), $0.pressure >= 0 ? $0.pressure : nil) }

        // Two points: add three in between to avoid "dash" lines on tapered strokes.
        if pts.count == 2 {
            let last = pts[1]
            pts = [pts[0]]
            for i in 1..<5 {
                let f = CGFloat(i) / 4
                // Like the original, interpolated points carry no pressure (they get the default).
                pts.append((pts[0].0.lerp(to: last.0, f), nil))
            }
        }
        // One point: add a second at a 1pt offset.
        if pts.count == 1 {
            pts.append((pts[0].0 + CGPoint(x: 1, y: 1), pts[0].1))
        }

        var result = [Point(point: pts[0].0, pressure: pts[0].1 ?? defaultFirstPressure, vector: CGPoint(x: 1, y: 1), distance: 0, runningLength: 0)]
        var hasReachedMinimumLength = false
        var runningLength: CGFloat = 0
        var previous = result[0]
        let max = pts.count - 1

        for i in 1..<pts.count {
            let point = options.isComplete && i == max ? pts[i].0 : previous.point.lerp(to: pts[i].0, t)
            if point == previous.point { continue }
            let distance = point.distance(to: previous.point)
            runningLength += distance
            // Ignore noise at the very start until the line has some length.
            if i < max && !hasReachedMinimumLength {
                if runningLength < size { continue }
                hasReachedMinimumLength = true
            }
            previous = Point(
                point: point,
                pressure: pts[i].1 ?? defaultPressure,
                vector: (previous.point - point).normalized,
                distance: distance,
                runningLength: runningLength
            )
            result.append(previous)
        }
        result[0].vector = result.count > 1 ? result[1].vector : .zero
        return result
    }

    // MARK: getStrokeOutlinePoints

    static func simulatePressure(_ previous: CGFloat, _ distance: CGFloat, _ size: CGFloat) -> CGFloat {
        let sp = min(1, distance / size)
        let rp = min(1, 1 - sp)
        return min(1, previous + (rp - previous) * (sp * rateOfPressureChange))
    }

    static func radius(_ size: CGFloat, _ thinning: CGFloat, _ pressure: CGFloat, _ easing: (CGFloat) -> CGFloat) -> CGFloat {
        size * easing(0.5 - thinning * (0.5 - pressure))
    }

    public static func outlinePoints(_ points: [Point], _ options: FreehandOptions) -> [CGPoint] {
        let size = options.size
        guard !points.isEmpty, size > 0 else { return [] }

        let totalLength = points[points.count - 1].runningLength
        let taperStart = options.taperStart
        let taperEnd = options.taperEnd
        let minDistance = pow(size * options.smoothing, 2)

        var left: [CGPoint] = []
        var right: [CGPoint] = []

        // Average the first few pressures so strokes don't start fat.
        var previousPressure = points.prefix(10).reduce(points[0].pressure) { acc, current in
            var pressure = current.pressure
            if options.simulatePressure {
                pressure = simulatePressure(acc, current.distance, size)
            }
            return (acc + pressure) / 2
        }

        var currentRadius = radius(size, options.thinning, points[points.count - 1].pressure, options.easing)
        var firstRadius: CGFloat?
        var previousVector = points[0].vector
        var previousLeft = points[0].point
        var previousRight = previousLeft
        var tempLeft = previousLeft
        var tempRight = previousRight
        var isPreviousSharpCorner = false

        for i in 0..<points.count {
            var pressure = points[i].pressure
            let point = points[i].point
            let vector = points[i].vector
            let isLast = i == points.count - 1

            if !isLast && totalLength - points[i].runningLength < endNoiseThreshold { continue }

            if options.thinning != 0 {
                if options.simulatePressure {
                    pressure = simulatePressure(previousPressure, points[i].distance, size)
                }
                currentRadius = radius(size, options.thinning, pressure, options.easing)
            } else {
                currentRadius = size / 2
            }
            if firstRadius == nil { firstRadius = currentRadius }

            let runningLength = points[i].runningLength
            let startStrength = runningLength < taperStart ? options.taperStartEasing(runningLength / taperStart) : 1
            let endStrength = totalLength - runningLength < taperEnd ? options.taperEndEasing((totalLength - runningLength) / taperEnd) : 1
            currentRadius = max(minRadius, currentRadius * min(startStrength, endStrength))

            let nextVector = (isLast ? points[i] : points[i + 1]).vector
            let nextDot = isLast ? 1 : vector.dot(nextVector)
            let previousDot = vector.dot(previousVector)
            let isSharpCorner = previousDot < 0 && !isPreviousSharpCorner
            let isNextSharpCorner = nextDot < 0

            if isSharpCorner || isNextSharpCorner {
                // Round the corner with a half-circle cap.
                let offset = previousVector.perpendicular * currentRadius
                let step = 1 / cornerCapSegments
                var t: CGFloat = 0
                while t <= 1 {
                    tempLeft = (point - offset).rotated(by: fixedPi * t, around: point)
                    left.append(tempLeft)
                    tempRight = (point + offset).rotated(by: fixedPi * -t, around: point)
                    right.append(tempRight)
                    t += step
                }
                previousLeft = tempLeft
                previousRight = tempRight
                if isNextSharpCorner { isPreviousSharpCorner = true }
                continue
            }
            isPreviousSharpCorner = false

            if isLast {
                let offset = vector.perpendicular * currentRadius
                left.append(point - offset)
                right.append(point + offset)
                continue
            }

            let offset = nextVector.lerp(to: vector, nextDot).perpendicular * currentRadius
            tempLeft = point - offset
            if i <= 1 || previousLeft.distanceSquared(to: tempLeft) > minDistance {
                left.append(tempLeft)
                previousLeft = tempLeft
            }
            tempRight = point + offset
            if i <= 1 || previousRight.distanceSquared(to: tempRight) > minDistance {
                right.append(tempRight)
                previousRight = tempRight
            }
            previousPressure = pressure
            previousVector = vector
        }

        let firstPoint = points[0].point
        let lastPoint = points.count > 1 ? points[points.count - 1].point : points[0].point + CGPoint(x: 1, y: 1)
        var startCap: [CGPoint] = []
        var endCap: [CGPoint] = []

        if points.count == 1 {
            if (taperStart == 0 && taperEnd == 0) || options.isComplete {
                return dot(firstPoint, firstRadius ?? currentRadius)
            }
        } else {
            if taperStart > 0 || (taperEnd > 0 && points.count == 1) {
                // Tapered start: no cap.
            } else if options.capStart, let firstRight = right.first {
                let step = 1 / startCapSegments
                var t = step
                while t <= 1 {
                    startCap.append(firstRight.rotated(by: fixedPi * t, around: firstPoint))
                    t += step
                }
            } else if let firstLeft = left.first, let firstRight = right.first {
                let corners = firstLeft - firstRight
                let a = corners * 0.5, b = corners * 0.51
                startCap = [firstPoint - a, firstPoint - b, firstPoint + b, firstPoint + a]
            }

            let direction = (-points[points.count - 1].vector).perpendicular
            if taperEnd > 0 || (taperStart > 0 && points.count == 1) {
                endCap.append(lastPoint)
            } else if options.capEnd {
                // 1.5 turns, so sharp turns at the very end still get a round cap.
                let start = lastPoint + direction * currentRadius
                let step = 1 / endCapSegments
                var t = step
                while t < 1 {
                    endCap.append(start.rotated(by: fixedPi * 3 * t, around: lastPoint))
                    t += step
                }
            } else {
                endCap = [
                    lastPoint + direction * currentRadius,
                    lastPoint + direction * (currentRadius * 0.99),
                    lastPoint - direction * (currentRadius * 0.99),
                    lastPoint - direction * currentRadius,
                ]
            }
        }
        return left + endCap + right.reversed() + startCap
    }

    private static func dot(_ center: CGPoint, _ radius: CGFloat) -> [CGPoint] {
        let offsetPoint = center + CGPoint(x: 1, y: 1)
        let start = center + (center - offsetPoint).perpendicular.normalized * -radius
        let step = 1 / startCapSegments
        var result: [CGPoint] = []
        var t = step
        while t <= 1 {
            result.append(start.rotated(by: fixedPi * 2 * t, around: center))
            t += step
        }
        return result
    }

    // MARK: Paths

    /// Smooth closed path through outline points: quadratic curves between midpoints
    /// (tldraw's getSvgPathFromStroke).
    public static func smoothPath(_ points: [CGPoint], closed: Bool = true) -> CGPath {
        let path = CGMutablePath()
        guard points.count >= 4 else {
            if let first = points.first {
                path.move(to: first)
                points.dropFirst().forEach { path.addLine(to: $0) }
                if closed { path.closeSubpath() }
            }
            return path
        }
        path.move(to: points[0])
        path.addQuadCurve(to: points[1].lerp(to: points[2], 0.5), control: points[1])
        for i in 2..<(points.count - 1) {
            path.addQuadCurve(to: points[i].lerp(to: points[i + 1], 0.5), control: points[i])
        }
        if closed { path.closeSubpath() }
        return path
    }
}

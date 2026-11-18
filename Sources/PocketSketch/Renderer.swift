import AppKit
import CoreGraphics

/// One drawing operation in page space (y down). The renderer describes shapes as a
/// list of these, and backends play them: Core Graphics for the canvas, PNG and PDF,
/// and the SVG writer for SVG. One description means every output looks the same.
public enum DrawOp {
    public struct Stroke {
        public var color: CGColor
        public var width: CGFloat
        public var dash: Dashes.Pattern?
    }

    case save
    case restore
    case transform(CGAffineTransform)
    /// Opacity for everything until the matching `endGroup` (composited as one layer).
    case beginGroup(alpha: CGFloat)
    case endGroup
    case clip(CGPath, evenOdd: Bool)
    case fill(CGPath, CGColor, evenOdd: Bool)
    case stroke(CGPath, Stroke)
    case shadow(offset: CGSize, blur: CGFloat, color: CGColor)
    case image(assetID: String, rect: CGRect)
    case text(NSAttributedString, rect: CGRect)
}

/// Describes shapes as drawing operations, and plays them into Core Graphics.
public final class SketchRenderer {
    public var theme: SketchTheme
    /// Returns the decoded image for an asset id.
    public var image: (String) -> CGImage? = { _ in nil }

    /// Paths are cached per shape and reused while the shape value is unchanged.
    private var cache: [String: Cached] = [:]

    private struct Cached {
        var shape: Shape
        var paths: ShapePaths
    }

    public init(theme: SketchTheme) {
        self.theme = theme
    }

    public func clearCache() { cache.removeAll() }

    /// Drops cached paths for shapes that no longer exist.
    public func prune(keeping ids: Set<String>) {
        cache = cache.filter { ids.contains($0.key) }
    }

    public struct Options {
        public var visible: CGRect = .infinite
        /// Shape whose text is being edited (its text is hidden; the editor shows it).
        public var editingID: String?
        /// Shapes drawn faded (about to be erased).
        public var dimmed: Set<String> = []

        public init() {}
    }

    // MARK: Public drawing

    /// Draws a page's shapes. `lookup` resolves arrow bindings (defaults to `shapes`).
    public func draw(_ shapes: [Shape], in context: CGContext, lookup: [String: Shape]? = nil, options: Options = Options()) {
        play(operations(shapes, lookup: lookup, options: options), in: context)
    }

    /// The drawing operations for shapes, in paint order.
    public func operations(_ shapes: [Shape], lookup: [String: Shape]? = nil, options: Options = Options()) -> [DrawOp] {
        let lookup = lookup ?? Dictionary(shapes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let visible = shapes.filter { options.visible.isInfinite || ShapeGeometry.renderBounds($0).intersects(options.visible) }
        var ops: [DrawOp] = []
        // Highlighters sit under all ink, with a light second pass on top that tints crossing ink.
        for shape in visible where shape.kind == .highlight { highlight(shape, alpha: 0.82, options, &ops) }
        for shape in visible where shape.kind != .highlight { shapeOps(shape, lookup: lookup, options: options, &ops) }
        for shape in visible where shape.kind == .highlight { highlight(shape, alpha: 0.35, options, &ops) }
        return ops
    }

    /// The live, unfinished stroke (drawn while the pen is down).
    public func drawLiveStroke(_ shape: Shape, in context: CGContext) {
        var ops: [DrawOp] = [.save, .transform(shape.transform)]
        if shape.kind == .highlight {
            ops.append(.beginGroup(alpha: 0.82))
            highlightStroke(shape, &ops)
            ops.append(.endGroup)
        } else {
            freehandOps(shape, complete: false, &ops)
        }
        ops.append(.restore)
        play(ops, in: context)
    }

    // MARK: Playing into Core Graphics

    public func play(_ ops: [DrawOp], in context: CGContext) {
        let needsAppKit = NSGraphicsContext.current?.cgContext !== context
        if needsAppKit {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        }
        defer { if needsAppKit { NSGraphicsContext.restoreGraphicsState() } }

        context.setLineCap(.round)
        context.setLineJoin(.round)
        for op in ops {
            switch op {
            case .save: context.saveGState()
            case .restore: context.restoreGState()
            case .transform(let t): context.concatenate(t)
            case .beginGroup(let alpha):
                context.saveGState()
                context.setAlpha(alpha)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            case .endGroup:
                context.endTransparencyLayer()
                context.restoreGState()
            case .clip(let path, let evenOdd):
                context.addPath(path)
                context.clip(using: evenOdd ? .evenOdd : .winding)
            case .fill(let path, let color, let evenOdd):
                context.addPath(path)
                context.setFillColor(color)
                context.fillPath(using: evenOdd ? .evenOdd : .winding)
            case .stroke(let path, let stroke):
                context.addPath(path)
                context.setStrokeColor(stroke.color)
                context.setLineWidth(stroke.width)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                if let dash = stroke.dash {
                    context.setLineDash(phase: dash.phase, lengths: [dash.dash, dash.gap])
                } else {
                    context.setLineDash(phase: 0, lengths: [])
                }
                context.strokePath()
            case .shadow(let offset, let blur, let color):
                // Core Graphics shadows assume y-up; the page is y-down.
                context.setShadow(offset: CGSize(width: offset.width, height: -offset.height), blur: blur, color: color)
            case .image(let id, let rect):
                guard let image = image(id) else {
                    context.setFillColor(theme.tint(.grey))
                    context.fill(rect)
                    continue
                }
                // Flip locally so the image isn't upside down in a y-down page.
                context.saveGState()
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
            case .text(let text, let rect):
                text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
    }

    // MARK: Shapes

    private func shapeOps(_ shape: Shape, lookup: [String: Shape], options: Options, _ ops: inout [DrawOp]) {
        var alpha = CGFloat(shape.style.opacity)
        if options.dimmed.contains(shape.id) { alpha *= 0.3 }
        let grouped = alpha < 1
        if grouped { ops.append(.beginGroup(alpha: alpha)) }
        defer { if grouped { ops.append(.endGroup) } }

        if shape.kind == .arrow {
            arrowOps(shape, lookup: lookup, options: options, &ops)
            return
        }
        ops.append(.save)
        ops.append(.transform(shape.transform))
        switch shape.kind {
        case .draw: freehandOps(shape, complete: true, &ops)
        case .rectangle, .ellipse, .diamond, .triangle: geoOps(shape, options: options, &ops)
        case .text: textOps(shape, options: options, &ops)
        case .note: noteOps(shape, options: options, &ops)
        case .image: ops.append(.image(assetID: shape.assetID ?? "", rect: CGRect(x: 0, y: 0, width: shape.width, height: shape.height)))
        case .arrow, .highlight: break
        }
        ops.append(.restore)
    }

    // MARK: Paths

    struct ShapePaths {
        var fill: CGPath?
        var stroke: CGPath?
        /// The stroke is a filled outline (freehand and hand-drawn styles).
        var strokeIsOutline = false
        /// Runs stroked separately so each gets its own perfect dash.
        var runs: [(path: CGPath, length: CGFloat, closed: Bool)] = []
    }

    private func paths(for shape: Shape) -> ShapePaths {
        if let cached = cache[shape.id], cached.shape == shape { return cached.paths }
        let built: ShapePaths
        switch shape.kind {
        case .draw: built = freehandPaths(shape, complete: true)
        case .rectangle, .ellipse, .diamond, .triangle: built = geoPaths(shape)
        default: built = ShapePaths()
        }
        cache[shape.id] = Cached(shape: shape, paths: built)
        return built
    }

    // MARK: Freehand

    /// perfect-freehand settings, following tldraw's draw shape.
    public static func freehandOptions(_ shape: Shape, complete: Bool) -> FreehandOptions {
        var options = FreehandOptions()
        let sw = shape.strokeWidth + (shape.scale ?? 1)
        options.isComplete = complete
        if shape.isPen == true {
            options.size = 1 + sw * 1.2
            options.thinning = 0.62
            options.streamline = 0.62
            options.smoothing = 0.62
            options.easing = { 0.65 * $0 + 0.35 * sin($0 * .pi / 2) }
            options.simulatePressure = false
        } else {
            options.size = sw
            options.thinning = 0.5
            options.streamline = min(0.74, max(0.64, 0.64 + (sw - 9) / 7 * 0.1))
            options.smoothing = 0.62
            options.easing = { sin($0 * .pi / 2) }
            options.simulatePressure = true
        }
        return options
    }

    private func freehandPaths(_ shape: Shape, complete: Bool) -> ShapePaths {
        let points = shape.points ?? []
        var result = ShapePaths()
        guard !points.isEmpty else { return result }
        let options = Self.freehandOptions(shape, complete: complete)
        if shape.style.dash == .draw {
            result.stroke = Freehand.smoothPath(Freehand.outline(points, options))
            result.strokeIsOutline = true
        } else {
            var centreOptions = options
            centreOptions.thinning = 0
            let centre = Freehand.strokePoints(points, centreOptions).map(\.point)
            let path = Freehand.smoothPath(centre + [points.last!.point], closed: false)
            result.stroke = path
            result.runs = [(path, polylineLength(centre), false)]
        }
        if complete, shape.isClosed == true, shape.style.fill != .none {
            result.fill = Freehand.smoothPath(Freehand.strokePoints(points, options).map(\.point), closed: true)
        }
        return result
    }

    private func freehandOps(_ shape: Shape, complete: Bool, _ ops: inout [DrawOp]) {
        let p = complete ? paths(for: shape) : freehandPaths(shape, complete: false)
        let color = theme.solid(shape.style.color)
        if let fill = p.fill { fillOps(fill, style: shape.style, bounds: fill.boundingBox, &ops) }
        guard let stroke = p.stroke else { return }
        if p.strokeIsOutline {
            ops.append(.fill(stroke, color, evenOdd: false))
        } else {
            strokeRuns(p.runs, dash: shape.style.dash, color: color, width: shape.strokeWidth, &ops)
        }
    }

    // MARK: Highlighter

    public static func highlightWidth(_ shape: Shape) -> CGFloat {
        let base: CGFloat = switch shape.style.size {
        case .xs: 14
        case .s: 20.16
        case .m: 26.88
        case .l: 40.32
        case .xl: 49.28
        }
        return base * (shape.scale ?? 1)
    }

    private func highlight(_ shape: Shape, alpha: CGFloat, _ options: Options, _ ops: inout [DrawOp]) {
        let a = alpha * CGFloat(shape.style.opacity) * (options.dimmed.contains(shape.id) ? 0.3 : 1)
        ops += [.save, .transform(shape.transform), .beginGroup(alpha: a)]
        highlightStroke(shape, &ops)
        ops += [.endGroup, .restore]
    }

    private func highlightStroke(_ shape: Shape, _ ops: inout [DrawOp]) {
        let points = shape.points ?? []
        guard !points.isEmpty else { return }
        var options = FreehandOptions()
        options.size = 1 + Self.highlightWidth(shape)
        options.thinning = 0
        options.streamline = 0.5
        options.smoothing = 0.5
        options.simulatePressure = false
        options.isComplete = true
        var centre = Freehand.strokePoints(points, options).map(\.point)
        if centre.count < 2 { centre = [points[0].point, points[0].point + CGPoint(x: 0.1, y: 0)] }
        let path = Freehand.smoothPath(centre, closed: false)
        ops.append(.stroke(path, DrawOp.Stroke(color: theme.highlight(shape.style.color), width: Self.highlightWidth(shape), dash: nil)))
    }

    // MARK: Geometric shapes

    private func geoPaths(_ shape: Shape) -> ShapePaths {
        var result = ShapePaths()
        let sw = shape.strokeWidth
        let rect = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
        let corners = shape.kind == .ellipse ? [] : ShapeGeometry.outline(shape)

        if shape.style.dash == .draw {
            if shape.kind == .ellipse {
                result.fill = SketchyPath.ellipse(in: rect, seed: shape.id, offset: 0, passes: 1)
                result.stroke = SketchyPath.ellipse(in: rect, seed: shape.id, offset: Self.handDrawnOffset(sw), passes: 2)
            } else {
                result.fill = SketchyPath.polygon(corners, seed: shape.id, offset: 0, roundness: sw * 2, passes: 1)
                result.stroke = SketchyPath.polygon(corners, seed: shape.id, offset: Self.handDrawnOffset(sw), roundness: sw * 2, passes: 2)
            }
            return result
        }
        let path = CGMutablePath()
        if shape.kind == .ellipse {
            path.addEllipse(in: rect)
            result.runs = [(path, ellipsePerimeter(rect.width / 2, rect.height / 2), true)]
        } else {
            path.addLines(between: corners)
            path.closeSubpath()
            // Each side is its own run so every corner gets a dash (tldraw's perfect dashes).
            result.runs = corners.indices.map { i in
                let a = corners[i], b = corners[(i + 1) % corners.count]
                let side = CGMutablePath()
                side.move(to: a)
                side.addLine(to: b)
                return (side, a.distance(to: b), false)
            }
        }
        result.fill = path
        result.stroke = path
        return result
    }

    /// How far hand-drawn corners wander: tldraw 1.x's 0.75 × stroke width, at least 1.5pt.
    static func handDrawnOffset(_ strokeWidth: CGFloat) -> CGFloat {
        max(1.5, strokeWidth * 0.75)
    }

    private func geoOps(_ shape: Shape, options: Options, _ ops: inout [DrawOp]) {
        let p = paths(for: shape)
        let rect = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
        if let fill = p.fill { fillOps(fill, style: shape.style, bounds: rect, &ops) }
        let color = theme.solid(shape.style.color)
        if shape.style.dash == .draw, let stroke = p.stroke {
            ops.append(.stroke(stroke, DrawOp.Stroke(color: color, width: shape.strokeWidth, dash: nil)))
        } else {
            strokeRuns(p.runs, dash: shape.style.dash, color: color, width: shape.strokeWidth, &ops)
        }
        if options.editingID != shape.id, let text = shape.text, !text.isEmpty {
            centeredText(TextLayout.attributed(shape, theme: theme), in: rect.insetBy(dx: TextLayout.labelPadding, dy: TextLayout.labelPadding), &ops)
        }
    }

    private func ellipsePerimeter(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        // Ramanujan's approximation.
        let h = pow(a - b, 2) / max(0.0001, pow(a + b, 2))
        return .pi * (a + b) * (1 + 3 * h / (10 + (4 - 3 * h).squareRoot()))
    }

    // MARK: Fills

    private func fillOps(_ path: CGPath, style: ShapeStyle, bounds: CGRect, _ ops: inout [DrawOp]) {
        switch style.fill {
        case .none:
            return
        case .semi:
            ops.append(.fill(path, theme.paper, evenOdd: false))
        case .solid:
            ops.append(.fill(path, theme.tint(style.color), evenOdd: false))
        case .pattern:
            // Paper with 45° hatching in the pattern colour (tldraw's pattern fill).
            ops.append(.fill(path, theme.paper, evenOdd: false))
            let hatch = CGMutablePath()
            let spacing: CGFloat = 8 * 2 / 3
            var offset = -bounds.height
            while offset < bounds.width + bounds.height {
                hatch.move(to: CGPoint(x: bounds.minX + offset, y: bounds.maxY))
                hatch.addLine(to: CGPoint(x: bounds.minX + offset + bounds.height, y: bounds.minY))
                offset += spacing
            }
            ops += [.save, .clip(path, evenOdd: false), .stroke(hatch, DrawOp.Stroke(color: theme.pattern(style.color), width: 1.25, dash: nil)), .restore]
        }
    }

    // MARK: Dashes

    private func strokeRuns(_ runs: [(path: CGPath, length: CGFloat, closed: Bool)], dash: SketchDash, color: CGColor, width: CGFloat, _ ops: inout [DrawOp]) {
        for run in runs {
            let pattern = Dashes.pattern(style: dash, length: run.length, strokeWidth: width, closed: run.closed)
            ops.append(.stroke(run.path, DrawOp.Stroke(color: color, width: width, dash: pattern)))
        }
    }

    private func polylineLength(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    // MARK: Arrows

    private func arrowOps(_ shape: Shape, lookup: [String: Shape], options: Options, _ ops: inout [DrawOp]) {
        let layout = Arrows.layout(shape, shapes: lookup)
        let color = theme.solid(shape.style.color)
        let sw = shape.strokeWidth

        var label: (NSAttributedString, CGRect)?
        if options.editingID != shape.id, let text = shape.text, !text.isEmpty {
            let attributed = TextLayout.attributed(shape, theme: theme)
            let size = TextLayout.measure(attributed, width: 260)
            label = (attributed, CGRect(x: layout.middle.x - size.width / 2, y: layout.middle.y - size.height / 2, width: size.width, height: size.height))
        }

        ops.append(.save)
        if let (_, rect) = label {
            // Leave a gap in the body around the label.
            let cut = CGMutablePath()
            cut.addRect(rect.insetBy(dx: -100_000, dy: -100_000))
            cut.addRoundedRect(in: rect.insetBy(dx: -TextLayout.arrowLabelPadding - 4, dy: -TextLayout.arrowLabelPadding), cornerWidth: 4, cornerHeight: 4)
            ops.append(.clip(cut, evenOdd: true))
        }
        strokeRuns([(layout.body, polylineLength(layout.polyline), false)], dash: shape.style.dash, color: color, width: sw, &ops)
        ops.append(.restore)

        for head in [layout.startHead, layout.endHead].compactMap({ $0 }) {
            if head.isFilled { ops.append(.fill(head.path, color, evenOdd: false)) }
            ops.append(.stroke(head.path, DrawOp.Stroke(color: color, width: sw, dash: nil)))
        }
        if let (text, rect) = label {
            ops.append(.text(text, rect: rect.insetBy(dx: -2, dy: 0)))
        }
    }

    // MARK: Text, notes

    private func textOps(_ shape: Shape, options: Options, _ ops: inout [DrawOp]) {
        guard options.editingID != shape.id else { return }
        let rect = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
            .insetBy(dx: TextLayout.textPadding, dy: TextLayout.textPadding)
        ops.append(.text(TextLayout.attributed(shape, theme: theme), rect: rect.insetBy(dx: -1, dy: 0)))
    }

    private func noteOps(_ shape: Shape, options: Options, _ ops: inout [DrawOp]) {
        let rect = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
        let body = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ops += [
            .save,
            .shadow(offset: CGSize(width: 0, height: 2), blur: 6, color: CGColor(gray: 0, alpha: theme.isDark ? 0.5 : 0.18)),
            .fill(body, theme.noteFill(shape.style.color), evenOdd: false),
            .restore,
        ]
        if options.editingID != shape.id, let text = shape.text, !text.isEmpty {
            centeredText(TextLayout.attributed(shape, theme: theme), in: rect.insetBy(dx: TextLayout.notePadding, dy: TextLayout.notePadding), &ops)
        }
    }

    private func centeredText(_ text: NSAttributedString, in rect: CGRect, _ ops: inout [DrawOp]) {
        let size = TextLayout.measure(text, width: rect.width)
        let y = rect.minY + max(0, (rect.height - size.height) / 2)
        ops.append(.text(text, rect: CGRect(x: rect.minX - 1, y: y, width: rect.width + 2, height: size.height + 2)))
    }
}

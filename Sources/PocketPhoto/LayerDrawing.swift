import AppKit
import CoreText
import PocketSketch

/// Draws layers with Core Graphics into a context whose y axis points down, in oriented pixels. The
/// screen and the export both draw through here, so what you see is what you save.
public enum LayerRenderer {
    public typealias Assets = (String) -> CGImage?

    /// The photo under the layers, so Pixelate can see it: `image` is drawn into `rect` (oriented pixels).
    public struct Backing {
        public var image: CGImage
        public var rect: CGRect
        public init(image: CGImage, rect: CGRect) { self.image = image; self.rect = rect }
    }

    /// Draws the layers bottom to top. A group's layers are drawn together, faded by the group's opacity,
    /// and not at all when the group is hidden.
    public static func draw(_ layers: [PhotoLayer], groups: [PhotoGroup] = [], in context: CGContext, assets: Assets,
                            backing: Backing? = nil) {
        var index = 0
        while index < layers.count {
            let layer = layers[index]
            guard let groupID = layer.group, let group = groups.first(where: { $0.id == groupID }) else {
                if layer.visible { draw(layer, below: layers[..<index], groups: groups, in: context, assets: assets, backing: backing) }
                index += 1
                continue
            }
            var end = index
            while end < layers.count, layers[end].group == groupID { end += 1 }
            if group.visible {
                // A fully opaque group passes its layers' blend modes through to what's under it; a faded
                // one is drawn as one picture and then faded.
                let faded = group.opacity < 1
                if faded {
                    context.saveGState()
                    context.setAlpha(group.opacity)
                    context.beginTransparencyLayer(auxiliaryInfo: nil)
                }
                for member in index..<end where layers[member].visible {
                    draw(layers[member], below: layers[..<member], groups: groups, in: context, assets: assets, backing: backing)
                }
                if faded {
                    context.endTransparencyLayer()
                    context.restoreGState()
                }
            }
            index = end
        }
    }

    /// Draws one layer; `below` is what's under it, which Pixelate blurs into blocks.
    public static func draw(_ layer: PhotoLayer, below: ArraySlice<PhotoLayer> = [], groups: [PhotoGroup] = [], in context: CGContext, assets: Assets,
                            backing: Backing? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        let box = bounds(of: layer)
        if layer.rotation != 0, layer.kind != .arrow, layer.kind != .line, !layer.kind.isMark {
            context.translateBy(x: box.midX, y: box.midY)
            context.rotate(by: layer.rotation * .pi / 180)
            context.translateBy(x: -box.midX, y: -box.midY)
        }
        // The whole layer is mixed with what's under it (a highlighter multiplies by default).
        context.setBlendMode(layer.effectiveBlend.cgBlendMode)
        context.setAlpha(layer.opacity)
        // One layer at a time, so a shape's fill and outline (or overlapping strokes) don't double up.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        switch layer.kind {
        case .rectangle, .ellipse:
            let path = shapePath(layer, in: layer.frame)
            if let fill = layer.shape.fill {
                context.addPath(path)
                context.setFillColor(fill.cgColor)
                context.fillPath()
            }
            if let stroke = layer.shape.stroke, layer.shape.strokeWidth > 0 {
                // Inside the box, so the outline never grows past the handles.
                let inset = layer.shape.strokeWidth / 2
                let inner = layer.frame.insetBy(dx: min(inset, layer.frame.width / 2), dy: min(inset, layer.frame.height / 2))
                context.addPath(shapePath(layer, in: inner, inset: inset))
                context.setStrokeColor(stroke.cgColor)
                context.setLineWidth(layer.shape.strokeWidth)
                context.setLineJoin(.miter)
                context.strokePath()
            }
        case .line:
            context.setStrokeColor(layer.line.color.cgColor)
            context.setLineWidth(layer.line.width)
            context.setLineCap(.round)
            if layer.line.dashed == true { context.setLineDash(phase: 0, lengths: dash(layer.line.width)) }
            context.move(to: layer.start)
            context.addLine(to: layer.end)
            context.strokePath()
        case .arrow:
            drawArrow(from: layer.start, to: layer.end, style: layer.line, in: context)
        case .drawing:
            for stroke in layer.strokes { draw(stroke, in: context) }
        case .image:
            if let asset = layer.asset, let image = assets(asset) {
                context.interpolationQuality = .high
                drawImage(image, in: layer.frame, context: context)
            }
        case .text:
            drawText(layer, box: box, in: context)
        case .redact, .highlight:
            context.setFillColor((layer.shape.fill ?? (layer.kind == .redact ? .black : .yellow)).cgColor)
            context.fill(layer.frame.standardized)
        case .pixelate:
            drawPixelated(layer.frame.standardized, blockSize: layer.pixelSize ?? 16, below: below, groups: groups, in: context,
                          assets: assets, backing: backing)
        }
    }

    /// A rectangle (rounded when asked) or an ellipse filling `rect`; `inset` shrinks the rounding with it.
    static func shapePath(_ layer: PhotoLayer, in rect: CGRect, inset: CGFloat = 0) -> CGPath {
        guard layer.kind == .rectangle else { return CGPath(ellipseIn: rect, transform: nil) }
        let radius = min(max(0, (layer.shape.cornerRadius ?? 0) - inset), rect.width / 2, rect.height / 2)
        guard radius > 0 else { return CGPath(rect: rect, transform: nil) }
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// Dashes that suit a line of this width.
    static func dash(_ width: Double) -> [CGFloat] { [max(2, width * 2.4), max(2, width * 1.8)] }

    /// Everything under `rect` (the photo and the layers below), redrawn into one pixel per block and
    /// scaled back up without smoothing.
    static func drawPixelated(_ rect: CGRect, blockSize: Double, below: ArraySlice<PhotoLayer>, groups: [PhotoGroup] = [], in context: CGContext,
                              assets: Assets, backing: Backing?) {
        guard rect.width >= 1, rect.height >= 1 else { return }
        let block = max(1, blockSize)
        let columns = max(1, Int((rect.width / block).rounded())), rows = max(1, Int((rect.height / block).rounded()))
        guard let small = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // The same y-down oriented space, squeezed so `rect` fills the small picture.
        small.translateBy(x: 0, y: CGFloat(rows))
        small.scaleBy(x: CGFloat(columns) / rect.width, y: -CGFloat(rows) / rect.height)
        small.translateBy(x: -rect.minX, y: -rect.minY)
        small.interpolationQuality = .high
        if let backing { drawImage(backing.image, in: backing.rect, context: small) }
        // Hidden or faded groups below look the same inside the blocks as outside them.
        draw(Array(below), groups: groups, in: small, assets: assets, backing: backing)
        guard let blocks = small.makeImage() else { return }
        context.interpolationQuality = .none
        drawImage(blocks, in: rect, context: context)
    }

    /// Draws a `CGImage` upright into `rect` of a context whose y axis points down.
    public static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    // MARK: Arrows and strokes

    public static func arrowHead(width: Double) -> (length: CGFloat, halfWidth: CGFloat) {
        let length = max(width * 3.6, 10)
        return (length, length * 0.55)
    }

    static func drawArrow(from start: CGPoint, to end: CGPoint, style: LineStyle, in context: CGContext) {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let both = style.doubleHead == true
        let (headLength, halfWidth) = arrowHead(width: style.width)
        let head = min(headLength, length * (both ? 0.4 : 0.6))
        let half = halfWidth * head / headLength
        let ux = dx / length, uy = dy / length
        context.setStrokeColor(style.color.cgColor)
        context.setFillColor(style.color.cgColor)
        context.setLineWidth(style.width)
        context.setLineCap(.round)
        if style.dashed == true { context.setLineDash(phase: 0, lengths: dash(style.width)) }
        // The shaft stops inside each head so its round cap doesn't poke out of the point.
        let tail = both ? CGPoint(x: start.x + ux * head * 0.7, y: start.y + uy * head * 0.7) : start
        context.move(to: tail)
        context.addLine(to: CGPoint(x: end.x - ux * head * 0.7, y: end.y - uy * head * 0.7))
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])
        context.setLineJoin(.round)
        context.setLineWidth(max(1, style.width * 0.35))
        let tips = both ? [(end, ux, uy), (start, -ux, -uy)] : [(end, ux, uy)]
        for (tip, vx, vy) in tips {
            let base = CGPoint(x: tip.x - vx * head, y: tip.y - vy * head)
            context.move(to: tip)
            context.addLine(to: CGPoint(x: base.x - vy * half, y: base.y + vx * half))
            context.addLine(to: CGPoint(x: base.x + vy * half, y: base.y - vx * half))
            context.closePath()
            context.drawPath(using: .fillStroke)
        }
    }

    /// A smooth path through the points (midpoint quadratic curves).
    public static func path(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y))
            return path
        }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for index in 1..<(points.count - 1) {
            let point = points[index], next = points[index + 1]
            path.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    static func draw(_ stroke: Stroke, in context: CGContext) {
        context.saveGState()
        context.addPath(path(through: stroke.points))
        context.setLineWidth(stroke.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if stroke.erase {
            context.setBlendMode(.clear)
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        } else {
            context.setStrokeColor(stroke.color.cgColor)
        }
        context.strokePath()
        context.restoreGState()
    }

    // MARK: Text

    public static func font(_ style: TextStyle) -> CTFont {
        let size = max(1, style.size)
        let weight: NSFont.Weight = switch style.weight {
        case .regular: .regular
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
        var font: NSFont
        switch style.font {
        case .sans: font = .systemFont(ofSize: size, weight: weight)
        case .serif: font = designed(.serif, size: size, weight: weight)
        case .mono: font = .monospacedSystemFont(ofSize: size, weight: weight)
        case .rounded: font = designed(.rounded, size: size, weight: weight)
        case .condensed: font = .systemFont(ofSize: size, weight: weight, width: .condensed)
        case .handwritten: font = SketchFonts.font(.draw, size: size / 1.15)
        }
        guard style.italic else { return font as CTFont }
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
        if let italic = NSFont(descriptor: descriptor, size: size), italic.fontDescriptor.symbolicTraits.contains(.italic) {
            return italic as CTFont
        }
        // No italic face (the hand-drawn font): slant it.
        var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(font as CTFont, size, &slant, nil)
    }

    private static func designed(_ design: NSFontDescriptor.SystemDesign, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    static func attributed(_ style: TextStyle, outline: Bool = false) -> NSAttributedString {
        var alignment: CTTextAlignment = switch style.align {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        var multiple = CGFloat(style.lineHeight ?? 1)
        let paragraph = withUnsafeMutableBytes(of: &alignment) { alignmentBytes in
            withUnsafeMutableBytes(of: &multiple) { multipleBytes in
                var settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignmentBytes.baseAddress!),
                    CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: multipleBytes.baseAddress!),
                ]
                return CTParagraphStyleCreate(&settings, settings.count)
            }
        }
        // Core Text's own keys, which take CGColor and CTParagraphStyle.
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(style),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        if let tracking = style.tracking, tracking != 0 {
            attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = style.size * tracking / 100
        }
        if outline, let color = style.outline {
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = color.cgColor
            // A percentage of the font size; positive draws the outline only.
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = 14
        }
        let content = style.content.isEmpty ? " " : style.content
        return NSAttributedString(string: content, attributes: attributes)
    }

    /// The text's own size (without the background's padding).
    public static func textSize(_ style: TextStyle) -> CGSize {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed(style))
        let size = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil,
                                                                CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), nil)
        return CGSize(width: ceil(size.width) + 1, height: ceil(size.height))
    }

    static func textPadding(_ style: TextStyle) -> CGSize {
        style.background == nil ? .zero : CGSize(width: style.size * 0.35, height: style.size * 0.18)
    }

    static func drawText(_ layer: PhotoLayer, box: CGRect, in context: CGContext) {
        let style = layer.text
        let padding = textPadding(style)
        if let background = style.background {
            context.setFillColor(background.cgColor)
            context.addPath(CGPath(roundedRect: box, cornerWidth: style.size * 0.25, cornerHeight: style.size * 0.25, transform: nil))
            context.fillPath()
        }
        let textBox = box.insetBy(dx: padding.width, dy: padding.height)
        context.saveGState()
        if style.shadow {
            context.setShadow(offset: CGSize(width: 0, height: style.size * 0.05), blur: style.size * 0.14,
                              color: CGColor(gray: 0, alpha: 0.55))
        }
        // Core Text lays out with y up: flip just around the text.
        context.translateBy(x: textBox.minX, y: textBox.maxY)
        context.scaleBy(x: 1, y: -1)
        let rect = CGRect(origin: .zero, size: textBox.size)
        if style.outline != nil {
            frameDraw(attributed(style, outline: true), rect: rect, context: context)
        }
        frameDraw(attributed(style), rect: rect, context: context)
        context.restoreGState()
    }

    private static func frameDraw(_ string: NSAttributedString, rect: CGRect, context: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        // A little extra height so the last line is never dropped by rounding.
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: rect.insetBy(dx: 0, dy: -2), transform: nil), nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
    }

    // MARK: Geometry

    /// The layer's box before rotation, in oriented pixels.
    public static func bounds(of layer: PhotoLayer) -> CGRect {
        switch layer.kind {
        case .rectangle, .ellipse, .image, .redact, .pixelate, .highlight:
            return layer.frame.standardized
        case .text:
            let size = textSize(layer.text), padding = textPadding(layer.text)
            let full = CGSize(width: size.width + padding.width * 2, height: size.height + padding.height * 2)
            return CGRect(x: layer.center.x - full.width / 2, y: layer.center.y - full.height / 2, width: full.width, height: full.height)
        case .arrow, .line:
            let pad = layer.kind == .arrow ? max(layer.line.width / 2, arrowHead(width: layer.line.width).halfWidth) : layer.line.width / 2
            return CGRect(x: min(layer.start.x, layer.end.x), y: min(layer.start.y, layer.end.y),
                          width: abs(layer.start.x - layer.end.x), height: abs(layer.start.y - layer.end.y)).insetBy(dx: -pad, dy: -pad)
        case .drawing:
            var box = CGRect.null
            for stroke in layer.strokes where !stroke.erase {
                for point in stroke.points {
                    box = box.union(CGRect(x: point.x - stroke.width / 2, y: point.y - stroke.width / 2, width: stroke.width, height: stroke.width))
                }
            }
            return box.isNull ? .zero : box
        }
    }

    /// The layer's corners on the image, rotation included.
    public static func corners(of layer: PhotoLayer) -> [CGPoint] {
        let box = bounds(of: layer)
        let points = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                      CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        guard layer.rotation != 0, layer.kind != .arrow, layer.kind != .line, !layer.kind.isMark else { return points }
        let center = CGPoint(x: box.midX, y: box.midY)
        return points.map { rotate($0, around: center, degrees: layer.rotation) }
    }

    public static func rotate(_ point: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        let angle = degrees * .pi / 180
        let x = point.x - center.x, y = point.y - center.y
        return CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
    }

    static func distance(_ point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }

    /// Whether `point` (oriented pixels) touches the layer, within `tolerance` pixels.
    public static func hitTest(_ layer: PhotoLayer, _ point: CGPoint, tolerance: CGFloat) -> Bool {
        switch layer.kind {
        case .arrow, .line:
            return distance(point, toSegment: layer.start, layer.end) <= layer.line.width / 2 + tolerance
        case .drawing:
            let box = bounds(of: layer)
            let local = rotate(point, around: CGPoint(x: box.midX, y: box.midY), degrees: -layer.rotation)
            guard box.insetBy(dx: -tolerance, dy: -tolerance).contains(local) else { return false }
            for stroke in layer.strokes where !stroke.erase {
                let reach = stroke.width / 2 + tolerance
                if stroke.points.count == 1, hypot(local.x - stroke.points[0].x, local.y - stroke.points[0].y) <= reach { return true }
                for (a, b) in zip(stroke.points, stroke.points.dropFirst()) where distance(local, toSegment: a, b) <= reach {
                    return true
                }
            }
            return false
        default:
            let box = bounds(of: layer)
            let local = rotate(point, around: CGPoint(x: box.midX, y: box.midY), degrees: -layer.rotation)
            return box.insetBy(dx: -tolerance, dy: -tolerance).contains(local)
        }
    }
}

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Turns drawing operations into SVG markup.
final class SVGWriter {
    private(set) var defs = ""
    private let image: (String) -> CGImage?
    private var clipCount = 0
    private var embedded: [String: String] = [:]

    init(image: @escaping (String) -> CGImage?) {
        self.image = image
    }

    func write(_ ops: [DrawOp]) -> String {
        var out = ""
        // Each save opens a <g>; transforms and clips inside it open more, all closed by restore.
        var openGroups: [Int] = []
        for op in ops {
            switch op {
            case .save:
                out += "<g>\n"
                openGroups.append(1)
            case .restore:
                let count = openGroups.popLast() ?? 0
                out += String(repeating: "</g>\n", count: count)
            case .transform(let t):
                out += "<g transform=\"matrix(\(n(t.a)) \(n(t.b)) \(n(t.c)) \(n(t.d)) \(n(t.tx)) \(n(t.ty)))\">\n"
                bump(&openGroups)
            case .beginGroup(let alpha):
                out += "<g opacity=\"\(n(alpha))\">\n"
                openGroups.append(1)
            case .endGroup:
                let count = openGroups.popLast() ?? 0
                out += String(repeating: "</g>\n", count: count)
            case .clip(let path, let evenOdd):
                clipCount += 1
                defs += "<clipPath id=\"c\(clipCount)\"><path d=\"\(Self.pathData(path))\" clip-rule=\"\(evenOdd ? "evenodd" : "nonzero")\"/></clipPath>\n"
                out += "<g clip-path=\"url(#c\(clipCount))\">\n"
                bump(&openGroups)
            case .fill(let path, let color, let evenOdd):
                out += "<path d=\"\(Self.pathData(path))\"\(fill(color))\(evenOdd ? " fill-rule=\"evenodd\"" : "")/>\n"
            case .stroke(let path, let stroke):
                var attributes = " fill=\"none\" stroke=\"\(Self.hex(stroke.color))\"\(opacity("stroke-opacity", stroke.color)) stroke-width=\"\(n(stroke.width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\""
                if let dash = stroke.dash {
                    attributes += " stroke-dasharray=\"\(n(dash.dash)) \(n(dash.gap))\" stroke-dashoffset=\"\(n(dash.phase))\""
                }
                out += "<path d=\"\(Self.pathData(path))\"\(attributes)/>\n"
            case .shadow:
                break
            case .image(let id, let rect):
                if let href = dataURL(for: id) {
                    out += "<image x=\"\(n(rect.minX))\" y=\"\(n(rect.minY))\" width=\"\(n(rect.width))\" height=\"\(n(rect.height))\" preserveAspectRatio=\"none\" href=\"\(href)\"/>\n"
                }
            case .text(let text, let rect):
                out += glyphs(text, in: rect)
            }
        }
        for count in openGroups.reversed() { out += String(repeating: "</g>\n", count: count) }
        return out
    }

    private func bump(_ groups: inout [Int]) {
        if groups.isEmpty { groups.append(0) }
        groups[groups.count - 1] += 1
    }

    // MARK: Text as outlines

    private func glyphs(_ text: NSAttributedString, in rect: CGRect) -> String {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: rect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        var out = ""
        let glyphRange = layout.glyphRange(for: container)
        layout.enumerateLineFragments(forGlyphRange: glyphRange) { lineRect, _, _, lineGlyphs, _ in
            for index in lineGlyphs.location..<NSMaxRange(lineGlyphs) {
                let charIndex = layout.characterIndexForGlyph(at: index)
                guard let font = storage.attribute(.font, at: charIndex, effectiveRange: nil) as? NSFont else { continue }
                let glyph = layout.cgGlyph(at: index)
                let location = layout.location(forGlyphAt: index)
                guard let outline = CTFontCreatePathForGlyph(font as CTFont, glyph, nil) else { continue }
                // Glyph outlines are y-up; place them on the baseline in the y-down page.
                var t = CGAffineTransform(translationX: rect.minX + lineRect.minX + location.x, y: rect.minY + lineRect.minY + location.y)
                    .scaledBy(x: 1, y: -1)
                guard let placed = outline.copy(using: &t), !placed.isEmpty else { continue }
                let color = (storage.attribute(.foregroundColor, at: charIndex, effectiveRange: nil) as? NSColor)?.cgColor ?? CGColor(gray: 0, alpha: 1)
                out += "<path d=\"\(Self.pathData(placed))\"\(self.fill(color))/>\n"
            }
        }
        return out
    }

    // MARK: Images

    private func dataURL(for id: String) -> String? {
        if let cached = embedded[id] { return cached }
        guard let cgImage = image(id) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let url = "data:image/png;base64," + (data as Data).base64EncodedString()
        embedded[id] = url
        return url
    }

    // MARK: Formatting

    private func fill(_ color: CGColor) -> String {
        " fill=\"\(Self.hex(color))\"\(opacity("fill-opacity", color))"
    }

    private func opacity(_ name: String, _ color: CGColor) -> String {
        let alpha = color.alpha
        return alpha < 0.999 ? " \(name)=\"\(n(alpha))\"" : ""
    }

    static func hex(_ color: CGColor) -> String {
        let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil) ?? color
        let c = srgb.components ?? [0, 0, 0, 1]
        let rgb: [CGFloat] = c.count >= 3 ? Array(c.prefix(3)) : [c[0], c[0], c[0]]
        return "#" + rgb.map { String(format: "%02x", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    static func pathData(_ path: CGPath) -> String {
        var d = ""
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: d += "M\(n(p[0].x)) \(n(p[0].y))"
            case .addLineToPoint: d += "L\(n(p[0].x)) \(n(p[0].y))"
            case .addQuadCurveToPoint: d += "Q\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y))"
            case .addCurveToPoint: d += "C\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y)) \(n(p[2].x)) \(n(p[2].y))"
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        return d
    }
}

private func n(_ value: CGFloat) -> String {
    let rounded = (value * 100).rounded() / 100
    if rounded == rounded.rounded(), abs(rounded) < 1e15 { return String(Int(rounded)) }
    return String(format: "%.2f", rounded)
}

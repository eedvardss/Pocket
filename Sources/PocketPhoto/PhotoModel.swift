import CoreGraphics
import Foundation

// The photo editor's document: everything about an edit is plain data, so undo is a snapshot, a project
// is one JSON file, and the screen and the export are drawn from the same values.
//
// Coordinates: the photo is first turned and flipped ("oriented"); straighten and perspective warp it
// inside that same rectangle. Crop and layers are in oriented pixels, top-left origin, so cropping never
// moves a layer relative to the photo. The output is the crop plus the frame around it.

/// A colour with alpha, 0…1.
public struct RGBA: Codable, Equatable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255, alpha)
    }

    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    public static let white = RGBA(1, 1, 1)
    public static let black = RGBA(0, 0, 0)
    public static let yellow = RGBA(hex: 0xFFD43B)
    public static let red = RGBA(hex: 0xFF453A)
    public static let blue = RGBA(hex: 0x0A84FF)
}

// MARK: - Photo settings

public struct Adjustments: Codable, Equatable, Sendable {
    // Light
    public var exposure: Double = 0
    public var brightness: Double = 0
    public var contrast: Double = 0
    public var highlights: Double = 0
    public var shadows: Double = 0
    // Colour
    public var saturation: Double = 0
    public var vibrance: Double = 0
    public var temperature: Double = 0
    public var tint: Double = 0
    // Detail
    public var sharpness: Double = 0
    public var blur: Double = 0
    // Effects
    public var vignette: Double = 0
    public var grain: Double = 0

    public init() {}

    public var isNeutral: Bool { self == Adjustments() }

    public enum Key: String, CaseIterable, Sendable {
        case exposure, brightness, contrast, highlights, shadows
        case saturation, vibrance, temperature, tint
        case sharpness, blur
        case vignette, grain

        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

        /// Sharpness, blur and grain only go one way.
        public var range: ClosedRange<Double> {
            switch self {
            case .sharpness, .blur, .grain: 0...100
            default: -100...100
            }
        }

        public var keyPath: WritableKeyPath<Adjustments, Double> {
            switch self {
            case .exposure: \.exposure
            case .brightness: \.brightness
            case .contrast: \.contrast
            case .highlights: \.highlights
            case .shadows: \.shadows
            case .saturation: \.saturation
            case .vibrance: \.vibrance
            case .temperature: \.temperature
            case .tint: \.tint
            case .sharpness: \.sharpness
            case .blur: \.blur
            case .vignette: \.vignette
            case .grain: \.grain
            }
        }
    }

    /// The panel's groups, in order.
    public static let groups: [(title: String, keys: [Key])] = [
        ("Light", [.exposure, .brightness, .contrast, .highlights, .shadows]),
        ("Color", [.saturation, .vibrance, .temperature, .tint]),
        ("Detail", [.sharpness, .blur]),
        ("Effects", [.vignette, .grain]),
    ]

    public subscript(key: Key) -> Double {
        get { self[keyPath: key.keyPath] }
        set { self[keyPath: key.keyPath] = newValue }
    }
}

public enum PhotoFilter: String, Codable, CaseIterable, Sendable {
    case original, cinematic, warm, cool, vintage, noir, fade, dramatic, mono, sepia, film, matte

    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public struct FrameStyle: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case none, border, polaroid
        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    public var kind: Kind = .none
    public var color: RGBA = .white
    /// Border thickness as a percentage of the photo's shorter side.
    public var width: Double = 4
    /// Rounds the output's outer corners, as a percentage of its shorter side (0…50).
    public var cornerRadius: Double = 0

    public init() {}
}

/// Turns, flips, straighten and perspective, then the crop.
public struct Geometry: Codable, Equatable, Sendable {
    /// Clockwise quarter turns, 0…3.
    public var quarterTurns = 0
    public var flipH = false
    public var flipV = false
    /// Degrees, −45…45, clockwise. The photo is zoomed in just enough to keep filling the frame.
    public var straighten: Double = 0
    /// −100…100. Positive widens the top (vertical) or the right (horizontal), correcting converging lines.
    public var perspectiveV: Double = 0
    public var perspectiveH: Double = 0
    /// In oriented pixels; nil keeps the whole photo.
    public var crop: CGRect?

    public init() {}

    public var hasWarp: Bool { straighten != 0 || perspectiveV != 0 || perspectiveH != 0 }
}

public enum CropAspect: String, CaseIterable, Sendable {
    case free = "Free", original = "Original", square = "1:1", fourThree = "4:3", threeTwo = "3:2"
    case sixteenNine = "16:9", fourFive = "4:5", nineSixteen = "9:16"

    /// Width over height, or nil when free. `original` uses the oriented photo's own ratio.
    public func ratio(oriented: CGSize) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: oriented.width / max(1, oriented.height)
        case .square: 1
        case .fourThree: 4.0 / 3
        case .threeTwo: 3.0 / 2
        case .sixteenNine: 16.0 / 9
        case .fourFive: 4.0 / 5
        case .nineSixteen: 9.0 / 16
        }
    }
}

// MARK: - Layers

public enum FontFamily: String, Codable, CaseIterable, Sendable {
    case sans, serif, mono, rounded, condensed, handwritten
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum FontWeight: String, Codable, CaseIterable, Sendable {
    case regular, semibold, bold, heavy
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum TextAlign: String, Codable, CaseIterable, Sendable {
    case left, center, right
}

public struct TextStyle: Codable, Equatable, Sendable {
    public var content = "Text"
    public var font: FontFamily = .sans
    /// In image pixels.
    public var size: Double = 64
    public var weight: FontWeight = .bold
    public var color: RGBA = .white
    public var align: TextAlign = .center
    public var italic = false
    public var shadow = true
    /// A rounded box behind the text.
    public var background: RGBA? = nil
    public var outline: RGBA? = nil
    /// Letter spacing, as a percentage of the font size (−20…100). Optional so older projects still open.
    public var tracking: Double?
    /// Line height as a multiple of the font's (0.7…3).
    public var lineHeight: Double?

    public init() {}
}

public struct ShapeStyle: Codable, Equatable, Sendable {
    public var fill: RGBA? = nil
    public var stroke: RGBA? = .red
    public var strokeWidth: Double = 8
    /// Rectangles only, in pixels.
    public var cornerRadius: Double?

    public init() {}
}

public struct LineStyle: Codable, Equatable, Sendable {
    public var color: RGBA = .red
    public var width: Double = 8
    /// A head at the start too (arrows).
    public var doubleHead: Bool?
    public var dashed: Bool?

    public init() {}
}

public struct Stroke: Codable, Equatable, Sendable {
    public var points: [CGPoint]
    public var width: Double
    public var color: RGBA
    /// Rubs out what's under it in the same drawing layer.
    public var erase = false

    public init(points: [CGPoint], width: Double, color: RGBA, erase: Bool = false) {
        self.points = points; self.width = width; self.color = color; self.erase = erase
    }
}

public struct PhotoLayer: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case text, rectangle, ellipse, arrow, line, drawing, image
        /// Boxes that hide or mark what's under them.
        case redact, pixelate, highlight

        /// Kinds drawn as a box that can't be rotated.
        public var isMark: Bool { self == .redact || self == .pixelate || self == .highlight }

        public var title: String {
            switch self {
            case .text: "Text"
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            case .arrow: "Arrow"
            case .line: "Line"
            case .drawing: "Drawing"
            case .image: "Image"
            case .redact: "Redaction"
            case .pixelate: "Pixelate"
            case .highlight: "Highlight"
            }
        }

        public var symbol: String {
            switch self {
            case .text: "textformat"
            case .rectangle: "rectangle"
            case .ellipse: "circle"
            case .arrow: "arrow.up.right"
            case .line: "line.diagonal"
            case .drawing: "paintbrush.pointed"
            case .image: "photo"
            case .redact: "rectangle.fill"
            case .pixelate: "checkerboard.rectangle"
            case .highlight: "highlighter"
            }
        }
    }

    public var id = UUID()
    public var kind: Kind
    public var name: String
    public var visible = true
    public var locked = false
    public var opacity: Double = 1
    /// Degrees, clockwise, about the layer's centre.
    public var rotation: Double = 0

    /// Rectangle, ellipse, image, redaction, pixelate and highlight.
    public var frame: CGRect = .zero
    /// Text: where its box is centred.
    public var center: CGPoint = .zero
    /// Arrow and line.
    public var start: CGPoint = .zero
    public var end: CGPoint = .zero
    /// Drawing.
    public var strokes: [Stroke] = []

    public var text = TextStyle()
    /// Rectangle and ellipse; a redaction's or highlight's colour is its fill.
    public var shape = ShapeStyle()
    public var line = LineStyle()
    /// Image: the asset's file name in the project.
    public var asset: String?
    /// Pixelate: the size of a block, in oriented pixels. Optional so older projects still open.
    public var pixelSize: Double?
    /// How the layer mixes with what's under it; nil is normal (a highlight multiplies).
    public var blend: BlendMode?
    /// The group the layer belongs to. A group's layers are always next to each other in the stack.
    public var group: UUID?

    public init(kind: Kind, name: String? = nil) {
        self.kind = kind
        self.name = name ?? kind.title
    }
}

// MARK: - Document

public struct PhotoDocument: Codable, Equatable, Sendable {
    /// The photo upright (its EXIF orientation applied), in pixels.
    public var sourceSize: CGSize
    public var geometry = Geometry()
    public var adjust = Adjustments()
    public var filter: PhotoFilter = .original
    /// 0…100.
    public var filterAmount: Double = 100
    public var frame = FrameStyle()
    /// Bottom to top.
    public var layers: [PhotoLayer] = []
    /// Groups of layers. Optional so older projects still open.
    public var groups: [PhotoGroup]?

    public init(sourceSize: CGSize) {
        self.sourceSize = sourceSize
    }

    /// The photo after its quarter turns.
    public var orientedSize: CGSize {
        geometry.quarterTurns % 2 == 0 ? sourceSize : CGSize(width: sourceSize.height, height: sourceSize.width)
    }

    public var orientedBounds: CGRect { CGRect(origin: .zero, size: orientedSize) }

    /// The crop in oriented pixels (the whole photo when not cropped).
    public var cropRect: CGRect { (geometry.crop ?? orientedBounds).intersection(orientedBounds).integral }

    /// Room the frame adds on each side, in output pixels.
    public var frameInsets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        let crop = cropRect
        let side = min(crop.width, crop.height)
        switch frame.kind {
        case .none:
            return (0, 0, 0, 0)
        case .border:
            let w = (side * frame.width / 100).rounded()
            return (w, w, w, w)
        case .polaroid:
            let w = (side * max(2, frame.width) / 100).rounded()
            return (w, w, (side * 0.22).rounded() + w, w)
        }
    }

    /// The finished image's size, in pixels.
    public var outputSize: CGSize {
        let crop = cropRect, inset = frameInsets
        return CGSize(width: crop.width + inset.left + inset.right, height: crop.height + inset.top + inset.bottom)
    }

    /// Where the cropped photo sits in the output.
    public var photoRectInOutput: CGRect {
        let crop = cropRect, inset = frameInsets
        return CGRect(x: inset.left, y: inset.top, width: crop.width, height: crop.height)
    }

    /// Maps oriented pixels into the output (crop, then frame).
    public var orientedToOutput: CGAffineTransform {
        let crop = cropRect, inset = frameInsets
        return CGAffineTransform(translationX: inset.left - crop.minX, y: inset.top - crop.minY)
    }

    public var corner: CGFloat {
        let size = outputSize
        return min(size.width, size.height) * frame.cornerRadius / 100
    }

    // MARK: Turning and flipping

    /// Turns the photo a quarter clockwise (or anticlockwise), carrying the crop and the layers with it.
    public mutating func turn(clockwise: Bool) {
        let size = orientedSize
        let map: (CGPoint) -> CGPoint = clockwise
            ? { CGPoint(x: size.height - $0.y, y: $0.x) }
            : { CGPoint(x: $0.y, y: size.width - $0.x) }
        geometry.quarterTurns = (geometry.quarterTurns + (clockwise ? 1 : 3)) % 4
        // A flip before a quarter turn is the other flip after it.
        swap(&geometry.flipH, &geometry.flipV)
        geometry.crop = geometry.crop.map { Self.mapRect($0, map) }
        for index in layers.indices {
            layers[index].transform(map, swapsAxes: true, rotationDelta: clockwise ? 90 : -90, mirrors: false)
        }
    }

    public mutating func flip(horizontal: Bool) {
        let size = orientedSize
        let map: (CGPoint) -> CGPoint = horizontal
            ? { CGPoint(x: size.width - $0.x, y: $0.y) }
            : { CGPoint(x: $0.x, y: size.height - $0.y) }
        if horizontal { geometry.flipH.toggle() } else { geometry.flipV.toggle() }
        geometry.crop = geometry.crop.map { Self.mapRect($0, map) }
        for index in layers.indices {
            layers[index].transform(map, swapsAxes: false, rotationDelta: 0, mirrors: true)
        }
    }

    static func mapRect(_ rect: CGRect, _ map: (CGPoint) -> CGPoint) -> CGRect {
        let a = map(CGPoint(x: rect.minX, y: rect.minY)), b = map(CGPoint(x: rect.maxX, y: rect.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The largest crop of `ratio` that fits the photo, centred on `center` as far as it can be.
    public func crop(ratio: CGFloat, around center: CGPoint) -> CGRect {
        let bounds = orientedBounds
        var width = bounds.width, height = width / ratio
        if height > bounds.height { height = bounds.height; width = height * ratio }
        let x = min(max(center.x - width / 2, 0), bounds.width - width)
        let y = min(max(center.y - height / 2, 0), bounds.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

extension PhotoLayer {
    /// Moves the layer with the photo when it's turned or flipped.
    mutating func transform(_ map: (CGPoint) -> CGPoint, swapsAxes: Bool, rotationDelta: Double, mirrors: Bool) {
        switch kind {
        case .rectangle, .ellipse, .image, .redact, .pixelate, .highlight:
            let c = map(CGPoint(x: frame.midX, y: frame.midY))
            let size = frame.size
            if kind == .image {
                // A picture turns with the photo; it isn't redrawn on its side, so the box keeps its shape.
                frame = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
                rotation += rotationDelta
            } else {
                let s = swapsAxes ? CGSize(width: size.height, height: size.width) : size
                frame = CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
            }
        case .text:
            center = map(center)
            rotation += rotationDelta
        case .arrow, .line:
            start = map(start)
            end = map(end)
        case .drawing:
            for index in strokes.indices { strokes[index].points = strokes[index].points.map(map) }
        }
        if mirrors, kind != .arrow, kind != .line, kind != .drawing { rotation = -rotation }
        rotation = Self.normalized(rotation)
    }

    static func normalized(_ degrees: Double) -> Double {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value <= -180 { value += 360 }
        return value
    }
}

// MARK: - Blending and groups

public enum BlendMode: String, Codable, CaseIterable, Sendable {
    case normal, multiply, screen, overlay, softLight, hardLight, darken, lighten
    case colorDodge, colorBurn, difference, exclusion, hue, saturation, color, luminosity

    public var title: String {
        switch self {
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        case .colorDodge: "Color Dodge"
        case .colorBurn: "Color Burn"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    public var cgBlendMode: CGBlendMode {
        switch self {
        case .normal: .normal
        case .multiply: .multiply
        case .screen: .screen
        case .overlay: .overlay
        case .softLight: .softLight
        case .hardLight: .hardLight
        case .darken: .darken
        case .lighten: .lighten
        case .colorDodge: .colorDodge
        case .colorBurn: .colorBurn
        case .difference: .difference
        case .exclusion: .exclusion
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        }
    }

    /// Where the menu puts a divider before this mode, as in other editors.
    public var startsSection: Bool { [.multiply, .screen, .overlay, .difference, .hue].contains(self) }
}

/// A named set of layers that move, hide, lock and fade together.
public struct PhotoGroup: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var visible = true
    public var locked = false
    public var opacity: Double = 1

    public init(name: String) { self.name = name }
}

extension PhotoLayer {
    /// The blend mode used to draw it.
    public var effectiveBlend: BlendMode { blend ?? (kind == .highlight ? .multiply : .normal) }
}

extension PhotoDocument {
    public var allGroups: [PhotoGroup] { groups ?? [] }

    public func group(_ id: UUID?) -> PhotoGroup? {
        guard let id else { return nil }
        return groups?.first { $0.id == id }
    }

    /// The layers in a group, bottom to top.
    public func members(of group: UUID) -> [PhotoLayer] { layers.filter { $0.group == group } }

    /// Whether a layer can be seen and touched: its own and its group's visibility and lock.
    public func isVisible(_ layer: PhotoLayer) -> Bool { layer.visible && (group(layer.group)?.visible ?? true) }
    public func isLocked(_ layer: PhotoLayer) -> Bool { layer.locked || (group(layer.group)?.locked ?? false) }

    /// Keeps each group's layers together (where its topmost layer is), and drops empty groups and
    /// references to groups that no longer exist.
    public mutating func normalizeGroups() {
        let known = Set(allGroups.map(\.id))
        for index in layers.indices where layers[index].group.map({ !known.contains($0) }) ?? false {
            layers[index].group = nil
        }
        var emitted = Set<UUID>()
        var reversed: [PhotoLayer] = []
        for layer in layers.reversed() {
            guard let group = layer.group else {
                reversed.append(layer)
                continue
            }
            guard !emitted.contains(group) else { continue }
            emitted.insert(group)
            reversed.append(contentsOf: layers.filter { $0.group == group }.reversed())
        }
        layers = reversed.reversed()
        if groups != nil {
            groups = groups?.filter { emitted.contains($0.id) }
            if groups?.isEmpty == true { groups = nil }
        }
    }
}

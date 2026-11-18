import CoreGraphics
import Foundation

// MARK: - Styles

public enum SketchColor: String, Codable, CaseIterable, Sendable {
    case black, grey, lightViolet, violet, blue, lightBlue, yellow, orange, green, lightGreen, lightRed, red, white
}

public enum SketchSize: String, Codable, CaseIterable, Sendable {
    /// Extra small: the thin pen users ask for.
    case xs, s, m, l, xl
}

public enum SketchDash: String, Codable, CaseIterable, Sendable {
    /// Hand-drawn: slightly wobbly, like a pen on paper.
    case draw
    case solid, dashed, dotted
}

public enum SketchFill: String, Codable, CaseIterable, Sendable {
    case none, semi, solid, pattern
}

public enum SketchFont: String, Codable, CaseIterable, Sendable {
    case draw, sans, serif, mono
}

public enum SketchAlign: String, Codable, CaseIterable, Sendable {
    case start, middle, end
}

public enum Arrowhead: String, Codable, CaseIterable, Sendable {
    case none, arrow, triangle, dot, bar, diamond
}

public struct ShapeStyle: Codable, Equatable, Sendable {
    public var color: SketchColor = .black
    public var size: SketchSize = .m
    public var dash: SketchDash = .draw
    public var fill: SketchFill = .none
    public var font: SketchFont = .draw
    public var align: SketchAlign = .middle
    public var opacity: Double = 1
    public var startArrowhead: Arrowhead = .none
    public var endArrowhead: Arrowhead = .arrow

    public init() {}
}

// MARK: - Shapes

public enum ShapeKind: String, Codable, CaseIterable, Sendable {
    /// Freehand pen stroke.
    case draw
    /// Wide, translucent freehand stroke drawn under other ink.
    case highlight
    case rectangle, ellipse, diamond, triangle
    /// Straight or curved line with optional arrowheads, which can attach to shapes.
    case arrow
    case text
    /// Sticky note: a coloured square with centred text.
    case note
    case image
}

/// One sampled pen position. `pressure` is 0…1; 0.5 when the device has none.
public struct StrokePoint: Codable, Equatable, Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var pressure: CGFloat

    public init(x: CGFloat, y: CGFloat, pressure: CGFloat = 0.5) {
        self.x = x
        self.y = y
        self.pressure = pressure
    }

    public var point: CGPoint { CGPoint(x: x, y: y) }
}

/// Where an arrow end attaches to another shape.
public struct ArrowBinding: Codable, Equatable, Sendable {
    public var shapeID: String
    /// Anchor inside the target's unrotated frame, 0…1 on each axis.
    public var anchor: CGPoint
    /// Precise bindings point at the anchor; imprecise ones aim at the shape's centre.
    public var isPrecise: Bool
    /// Exact bindings end right at the anchor instead of stopping at the outline (⌥ while drawing).
    public var isExact: Bool?

    public init(shapeID: String, anchor: CGPoint, isPrecise: Bool, isExact: Bool = false) {
        self.shapeID = shapeID
        self.anchor = anchor
        self.isPrecise = isPrecise
        self.isExact = isExact ? true : nil
    }
}

public struct Shape: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: ShapeKind
    /// Top-left of the unrotated frame, in page coordinates.
    public var x: CGFloat
    public var y: CGFloat
    public var width: CGFloat
    public var height: CGFloat
    /// Radians, clockwise, around the frame's centre.
    public var rotation: CGFloat = 0
    public var style = ShapeStyle()

    /// Draw/highlight points, relative to (x, y).
    public var points: [StrokePoint]?
    /// True when the points came from a pressure-sensitive pen.
    public var isPen: Bool?
    /// Whether a freehand stroke is closed (end drawn back near the start).
    public var isClosed: Bool?

    /// Arrow ends, relative to (x, y).
    public var start: CGPoint?
    public var end: CGPoint?
    /// Perpendicular offset of the arrow's midpoint; 0 is straight.
    public var bend: CGFloat?
    /// Route the arrow with right angles instead of a straight line or arc.
    public var elbow: Bool?
    public var startBinding: ArrowBinding?
    public var endBinding: ArrowBinding?

    /// Text for text shapes, notes, and labels inside geometric shapes and arrows.
    public var text: String?
    /// The same text with formatting (bold, italic, underline, strikethrough), as RTF.
    /// `text` always holds the plain version for search and fallbacks.
    public var richText: Data?
    /// Text shapes either grow with their content or wrap at a fixed width.
    public var autoSize: Bool?
    /// Extra text scale (text shapes resized with their corners keep crisp text this way).
    public var scale: CGFloat?
    /// Image data, by asset id.
    public var assetID: String?

    public var groupID: String?
    public var locked: Bool?

    public init(id: String = Shape.newID(), kind: ShapeKind, frame: CGRect, style: ShapeStyle = ShapeStyle()) {
        self.id = id
        self.kind = kind
        self.x = frame.minX
        self.y = frame.minY
        self.width = frame.width
        self.height = frame.height
        self.style = style
    }

    public static func newID() -> String {
        "shape:" + UUID().uuidString.lowercased()
    }

    public var frame: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            x = newValue.minX
            y = newValue.minY
            width = newValue.width
            height = newValue.height
        }
    }

    public var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }
    public var isLocked: Bool { locked ?? false }
}

/// An image stored once and referenced by shapes. The bytes live in a file
/// next to the document (see SketchStore), so the JSON stays small.
public struct SketchAsset: Codable, Equatable, Sendable {
    public var id: String
    /// File name inside the store's assets folder.
    public var fileName: String
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(id: String, fileName: String, pixelWidth: Int, pixelHeight: Int) {
        self.id = id
        self.fileName = fileName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct SketchPage: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Back to front.
    public var shapes: [Shape]
    /// Where the view was last time, so reopening returns to the same spot.
    public var cameraX: CGFloat = 0
    public var cameraY: CGFloat = 0
    public var zoom: CGFloat = 1
    /// The page's background colour as "#RRGGBB"; nil follows light/dark mode.
    public var background: String?

    public init(id: String = "page:" + UUID().uuidString.lowercased(), name: String, shapes: [Shape] = []) {
        self.id = id
        self.name = name
        self.shapes = shapes
    }
}

public struct SketchDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = SketchDocument.currentVersion
    public var pages: [SketchPage]
    public var currentPageID: String
    public var assets: [String: SketchAsset] = [:]

    /// A document always has at least one page.
    public init(pages: [SketchPage] = []) {
        self.pages = pages.isEmpty ? [SketchPage(name: "Page 1")] : pages
        self.currentPageID = self.pages[0].id
    }

    public var currentPageIndex: Int {
        pages.firstIndex { $0.id == currentPageID } ?? 0
    }
}

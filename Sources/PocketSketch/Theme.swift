import AppKit
import CoreGraphics

/// Colours and sizes, from tldraw's default theme (defaultThemes.ts,
/// default-shape-constants.ts) so drawings look as good as tldraw's.
public struct SketchTheme: Sendable, Equatable {
    public let isDark: Bool
    /// A page's own background colour (0xRRGGBB); nil uses the theme's default.
    public let customBackground: UInt32?

    public init(isDark: Bool, customBackground: UInt32? = nil) {
        self.isDark = isDark
        self.customBackground = customBackground
    }

    public static let light = SketchTheme(isDark: false)
    public static let dark = SketchTheme(isDark: true)

    /// The theme for a page: its own background if it has one (with ink that suits that
    /// background's brightness), otherwise the system's light or dark mode.
    public static func forPage(_ page: SketchPage, systemDark: Bool) -> SketchTheme {
        guard let value = page.background.flatMap(parseHex) else { return SketchTheme(isDark: systemDark) }
        return SketchTheme(isDark: luminance(value) < 0.45, customBackground: value)
    }

    /// Background presets that keep every ink colour readable.
    public static let backgroundPresets: [(name: String, hex: String)] = [
        ("Paper", "#F9FAFB"),
        ("White", "#FFFFFF"),
        ("Cream", "#FBF5E6"),
        ("Mist", "#EEF2F7"),
        ("Slate", "#2B3038"),
        ("Charcoal", "#101011"),
        ("Black", "#000000"),
        ("Chalkboard", "#1F3A2E"),
    ]

    public static func parseHex(_ text: String) -> UInt32? {
        var digits = text.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return value
    }

    public static func hexString(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let r = Int((rgb.redComponent * 255).rounded()), g = Int((rgb.greenComponent * 255).rounded()), b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Relative luminance (WCAG) of an sRGB colour, 0 (black) to 1 (white).
    public static func luminance(_ value: UInt32) -> CGFloat {
        func channel(_ shift: UInt32) -> CGFloat {
            let c = CGFloat((value >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    // MARK: Canvas

    public var background: CGColor {
        if let customBackground { return hex(customBackground) }
        return isDark ? CGColor(srgbRed: 0.062, green: 0.062, blue: 0.068, alpha: 1) : hex(0xF9FAFB)
    }
    /// The near-background "paper" used by the `semi` fill and pattern backgrounds.
    public var paper: CGColor {
        if let customBackground { return hex(customBackground) }
        return isDark ? hex(0x010403) : hex(0xFCFFFE)
    }
    public var text: CGColor { isDark ? hex(0xF8F9FA) : hex(0x000000) }
    public var gridDot: CGColor { isDark ? CGColor(gray: 0.40, alpha: 1) : CGColor(gray: 0.43, alpha: 1) }
    public var selection: CGColor { CGColor(srgbRed: 0.188, green: 0.467, blue: 0.937, alpha: 1) }
    public var selectionFill: CGColor { CGColor(srgbRed: 0.18, green: 0.56, blue: 1, alpha: 0.12) }
    public var snapLine: CGColor { CGColor(srgbRed: 0.918, green: 0.278, blue: 0.278, alpha: 1) }
    public var brushFill: CGColor { CGColor(gray: 0.56, alpha: 0.10) }
    public var brushStroke: CGColor { CGColor(gray: 0.56, alpha: 0.25) }

    // MARK: Shape colours

    private typealias Swatch = (solid: UInt32, semi: UInt32, pattern: UInt32, highlight: UInt32)

    private static let lightSwatches: [SketchColor: Swatch] = [
        .black: (0x1D1D1D, 0xE8E8E8, 0x494949, 0xFDDD00),
        .grey: (0x9FA8B2, 0xECEEF0, 0xBCC3C9, 0xCBE7F1),
        .lightViolet: (0xE085F4, 0xF5EAFA, 0xE9ACF8, 0xFF88FF),
        .violet: (0xAE3EC9, 0xECDCF2, 0xBD63D3, 0xC77CFF),
        .blue: (0x4465E9, 0xDCE1F8, 0x6681EE, 0x10ACFF),
        .lightBlue: (0x4BA1F1, 0xDDEDFA, 0x6FBBF8, 0x00F4FF),
        .yellow: (0xF1AC4B, 0xF9F0E6, 0xFECB92, 0xFDDD00),
        .orange: (0xE16919, 0xF8E2D4, 0xF78438, 0xFFA500),
        .green: (0x099268, 0xD3E9E3, 0x39A785, 0x00FFC8),
        .lightGreen: (0x4CB05E, 0xDBF0E0, 0x65CB78, 0x65F641),
        .lightRed: (0xF87777, 0xF4DADB, 0xFE9E9E, 0xFF7FA3),
        .red: (0xE03131, 0xF4DADB, 0xE55959, 0xFF636E),
        .white: (0xFFFFFF, 0xF5F5F5, 0xF9F9F9, 0xFFFFFF),
    ]

    private static let darkSwatches: [SketchColor: Swatch] = [
        .black: (0xF2F2F2, 0x2C3036, 0x989898, 0xD2B700),
        .grey: (0x9398B0, 0x33373C, 0x7C8187, 0x9CB4CB),
        .lightViolet: (0xE599F7, 0x383442, 0x9770A9, 0xC400C7),
        .violet: (0xAE3EC9, 0x342938, 0x763A8B, 0x9E00EE),
        .blue: (0x4F72FC, 0x262D40, 0x3A4B9E, 0x0079D2),
        .lightBlue: (0x4DABF7, 0x2A3642, 0x4D7AA9, 0x00BDC8),
        .yellow: (0xFFC034, 0x3B352B, 0xFECB92, 0xD2B700),
        .orange: (0xF76707, 0x3B2E27, 0x9F552D, 0xD07A00),
        .green: (0x099268, 0x253231, 0x366A53, 0x009774),
        .lightGreen: (0x40C057, 0x2A3830, 0x4E874E, 0x00A000),
        .lightRed: (0xFF8787, 0x3C2B2B, 0xA56767, 0xDB005B),
        .red: (0xE03131, 0x382726, 0x8F3734, 0xDE002C),
        .white: (0xF3F3F3, 0xF5F5F5, 0xF9F9F9, 0xFFFFFF),
    ]

    private func swatch(_ color: SketchColor) -> Swatch {
        (isDark ? Self.darkSwatches : Self.lightSwatches)[color]!
    }

    /// Strokes, text and the full-colour fill.
    public func solid(_ color: SketchColor) -> CGColor { hex(swatch(color).solid) }
    /// The light tint used by the `solid` fill (tldraw's naming).
    public func tint(_ color: SketchColor) -> CGColor { hex(swatch(color).semi) }
    public func pattern(_ color: SketchColor) -> CGColor { hex(swatch(color).pattern) }
    public func highlight(_ color: SketchColor) -> CGColor { hex(swatch(color).highlight) }

    /// Sticky-note backgrounds: soft, paper-like versions of each colour that dark text reads well on.
    private static let noteSwatches: [SketchColor: UInt32] = [
        .black: 0xFFE68A, .grey: 0xE3E7EB, .lightViolet: 0xF6D5FB, .violet: 0xE5C8F0,
        .blue: 0xCBD6FA, .lightBlue: 0xC9E5FB, .yellow: 0xFFE68A, .orange: 0xFFD3AE,
        .green: 0xBFE6D5, .lightGreen: 0xD3F0C8, .lightRed: 0xFDD3D3, .red: 0xF8C4C4,
        .white: 0xFFFFFF,
    ]

    public func noteFill(_ color: SketchColor) -> CGColor {
        let base = Self.noteSwatches[color] ?? 0xFFE68A
        return isDark ? hex(base, alpha: 0.9) : hex(base)
    }

    public var noteText: CGColor { hex(0x1D1D1D) }

    public func nsColor(_ color: CGColor) -> NSColor { NSColor(cgColor: color) ?? .black }

    private func hex(_ value: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Sizes

public extension SketchSize {
    /// Stroke width for shapes, lines and arrows.
    var strokeWidth: CGFloat {
        switch self {
        case .xs: 1
        case .s: 2
        case .m: 3.5
        case .l: 5
        case .xl: 10
        }
    }

    /// Text shapes.
    var fontSize: CGFloat {
        switch self {
        case .xs: 14
        case .s: 18
        case .m: 24
        case .l: 36
        case .xl: 44
        }
    }

    /// Labels inside shapes and on sticky notes.
    var labelFontSize: CGFloat {
        switch self {
        case .xs: 14
        case .s: 18
        case .m: 22
        case .l: 26
        case .xl: 32
        }
    }

    /// Labels on arrows.
    var arrowLabelFontSize: CGFloat {
        switch self {
        case .xs: 14
        case .s: 18
        case .m: 20
        case .l: 24
        case .xl: 28
        }
    }
}

// MARK: - Fonts

public enum SketchFonts {
    /// Registers the bundled hand-drawn font once. Falls back to the system's rounded design.
    nonisolated(unsafe) private static var registered = false
    nonisolated(unsafe) public static var handwritingURL: URL?

    static func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        if let url = handwritingURL {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    public static let handwritingName = "Caveat Brush"

    public static func font(_ style: SketchFont, size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        registerIfNeeded()
        var font: NSFont
        switch style {
        case .draw:
            if let hand = NSFont(name: handwritingName, size: size * 1.15) {
                font = hand
            } else {
                font = designed(.rounded, size: size)
            }
        case .sans: font = NSFont.systemFont(ofSize: size, weight: .medium)
        case .serif: font = designed(.serif, size: size)
        case .mono: font = NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: .medium)
        }
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if !traits.isEmpty {
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
            font = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        }
        return font
    }

    private static func designed(_ design: NSFontDescriptor.SystemDesign, size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .medium)
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// Line height multiple used for all canvas text (tldraw: 1.35).
    public static let lineHeight: CGFloat = 1.35
}

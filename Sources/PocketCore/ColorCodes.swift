import AppKit

/// An sRGB colour, 0…1 per channel.
public struct ColorValue: Codable, Equatable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = min(1, max(0, r)); self.g = min(1, max(0, g)); self.b = min(1, max(0, b)); self.a = min(1, max(0, a))
    }

    public init?(_ color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        self.init(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent), a: Double(srgb.alphaComponent))
    }

    public var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    // MARK: Formats

    private func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }

    public var hex: String {
        let base = String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
        return a < 1 ? base + String(format: "%02X", byte(a)) : base
    }

    public var rgb: String {
        a < 1 ? "rgba(\(byte(r)), \(byte(g)), \(byte(b)), \(Self.trim(a, 2)))" : "rgb(\(byte(r)), \(byte(g)), \(byte(b)))"
    }

    public var hsl: String {
        let (h, s, l) = hslComponents
        let body = "\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%"
        return a < 1 ? "hsla(\(body), \(Self.trim(a, 2)))" : "hsl(\(body))"
    }

    public var oklch: String {
        let (l, c, h) = oklchComponents
        let body = "\(Self.trim(l * 100, 1))% \(Self.trim(c, 3)) \(Self.trim(h, 1))"
        return a < 1 ? "oklch(\(body) / \(Self.trim(a, 2)))" : "oklch(\(body))"
    }

    public var swiftUI: String {
        let parts = "red: \(Self.trim(r, 3)), green: \(Self.trim(g, 3)), blue: \(Self.trim(b, 3))"
        return a < 1 ? "Color(\(parts), opacity: \(Self.trim(a, 2)))" : "Color(\(parts))"
    }

    static func trim(_ value: Double, _ places: Int) -> String {
        var text = String(format: "%.\(places)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    var hslComponents: (Double, Double, Double) {
        let high = max(r, g, b), low = min(r, g, b)
        let l = (high + low) / 2
        guard high != low else { return (0, 0, l) }
        let d = high - low
        let s = l > 0.5 ? d / (2 - high - low) : d / (high + low)
        var h: Double
        switch high {
        case r: h = (g - b) / d + (g < b ? 6 : 0)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        return (h, s, l)
    }

    static func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    static func gamma(_ value: Double) -> Double { value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055 }

    var oklchComponents: (Double, Double, Double) {
        let (lr, lg, lb) = (Self.linear(r), Self.linear(g), Self.linear(b))
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let c = hypot(A, B)
        var h = atan2(B, A) * 180 / .pi
        if h < 0 { h += 360 }
        return (L, c < 0.0005 ? 0 : c, c < 0.0005 ? 0 : h)
    }

    static func fromOKLCH(_ L: Double, _ c: Double, _ h: Double, alpha: Double) -> ColorValue {
        let A = c * cos(h * .pi / 180), B = c * sin(h * .pi / 180)
        let l = pow(L + 0.3963377774 * A + 0.2158037573 * B, 3)
        let m = pow(L - 0.1055613458 * A - 0.0638541728 * B, 3)
        let s = pow(L - 0.0894841775 * A - 1.2914855480 * B, 3)
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return ColorValue(r: gamma(r), g: gamma(g), b: gamma(b), a: alpha)
    }

    // MARK: Contrast

    /// WCAG relative luminance.
    public var luminance: Double {
        0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b)
    }

    /// WCAG contrast ratio between two colours, 1…21.
    public func contrast(with other: ColorValue) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // MARK: Reading codes

    /// Reads a colour code: #RGB, #RGBA, #RRGGBB, #RRGGBBAA (with or without #), rgb()/rgba(), hsl()/hsla()
    /// and oklch(), with commas or spaces, percentages and "/ alpha".
    public static func parse(_ raw: String) -> ColorValue? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ";"))).lowercased()
        guard !text.isEmpty, text.count <= 64 else { return nil }
        if let color = parseHex(text) { return color }
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else { return nil }
        let function = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        let inside = text[text.index(after: open)..<text.index(before: text.endIndex)]
        let tokens = inside.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "/", with: " / ")
            .split(separator: " ").map(String.init)
        var values: [String] = [], alpha: String?
        var afterSlash = false
        for token in tokens {
            if token == "/" { afterSlash = true; continue }
            if afterSlash { alpha = token } else { values.append(token) }
        }
        if values.count == 4, alpha == nil { alpha = values.removeLast() }
        guard values.count == 3 else { return nil }
        func number(_ token: String, scale: Double) -> Double? {
            if token.hasSuffix("%") { return Double(token.dropLast()).map { $0 / 100 * scale } }
            return Double(token.replacingOccurrences(of: "deg", with: ""))
        }
        let a = alpha.flatMap { number($0, scale: 1) } ?? 1
        guard (0...1).contains(a) else { return nil }
        switch function {
        case "rgb", "rgba":
            guard let r = number(values[0], scale: 255), let g = number(values[1], scale: 255), let b = number(values[2], scale: 255),
                  [r, g, b].allSatisfy({ (0...255).contains($0) }) else { return nil }
            return ColorValue(r: r / 255, g: g / 255, b: b / 255, a: a)
        case "hsl", "hsla":
            guard let h = number(values[0], scale: 360), let s = number(values[1], scale: 1), let l = number(values[2], scale: 1),
                  (0...1).contains(s), (0...1).contains(l) else { return nil }
            return fromHSL(h, s, l, alpha: a)
        case "oklch":
            guard var l = number(values[0], scale: 1), let c = number(values[1], scale: 0.4), let h = number(values[2], scale: 360) else { return nil }
            if !values[0].hasSuffix("%"), l > 1 { l /= 100 }
            return fromOKLCH(l, c, h, alpha: a)
        default:
            return nil
        }
    }

    static func parseHex(_ text: String) -> ColorValue? {
        var digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        // Without a #, only six or eight digits count (three could be a number).
        guard text.hasPrefix("#") || digits.count >= 6 else { return nil }
        if digits.count <= 4 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard let value = UInt64(digits, radix: 16) else { return nil }
        let hasAlpha = digits.count == 8
        let shift: UInt64 = hasAlpha ? 8 : 0
        let r = Double((value >> (16 + shift)) & 0xFF) / 255
        let g = Double((value >> (8 + shift)) & 0xFF) / 255
        let b = Double((value >> shift) & 0xFF) / 255
        let a = hasAlpha ? Double(value & 0xFF) / 255 : 1
        return ColorValue(r: r, g: g, b: b, a: a)
    }

    static func fromHSL(_ hue: Double, _ s: Double, _ l: Double, alpha: Double) -> ColorValue {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        guard s > 0 else { return ColorValue(r: l, g: l, b: l, a: alpha) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ t: Double) -> Double {
            var t = t
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        return ColorValue(r: channel(h + 1 / 3), g: channel(h), b: channel(h - 1 / 3), a: alpha)
    }
}

/// A colour that was picked from the screen or copied somewhere, as it was written.
public struct ColorEntry: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var color: ColorValue
    /// The code as it was copied ("rgb(255 0 0)"), or the hex of a picked colour.
    public var code: String
    public var date: Date
    public var copied: Bool

    public init(color: ColorValue, code: String, date: Date = Date(), copied: Bool) {
        self.color = color
        self.code = code
        self.date = date
        self.copied = copied
    }
}

/// Colours picked and copied, newest first, kept between launches. The same colour isn't listed twice:
/// picking or copying it again moves it to the top.
@MainActor
public final class ColorHistory: ObservableObject {
    @Published public private(set) var picked: [ColorEntry] = []
    @Published public private(set) var copied: [ColorEntry] = []
    private let defaults: UserDefaults
    public static let limit = 40
    static let key = "colorHistory"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let all = try? JSONDecoder().decode([ColorEntry].self, from: data) {
            picked = all.filter { !$0.copied }
            copied = all.filter(\.copied)
        }
    }

    public func add(_ entry: ColorEntry) {
        if entry.copied {
            copied.removeAll { $0.color.hex == entry.color.hex }
            copied.insert(entry, at: 0)
            copied = Array(copied.prefix(Self.limit))
        } else {
            picked.removeAll { $0.color.hex == entry.color.hex }
            picked.insert(entry, at: 0)
            picked = Array(picked.prefix(Self.limit))
        }
        save()
    }

    public func remove(_ entry: ColorEntry) {
        picked.removeAll { $0.id == entry.id }
        copied.removeAll { $0.id == entry.id }
        save()
    }

    public func clear(copied clearCopied: Bool) {
        if clearCopied { copied = [] } else { picked = [] }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(picked + copied) { defaults.set(data, forKey: Self.key) }
    }
}

/// Notices colour codes copied anywhere (#FF8800, rgb(…), hsl(…), oklch(…)) and keeps them in the history.
/// Only short plain-text copies are looked at, never private ones (password managers), and only when
/// macOS lets Pocket read other apps' copies without asking.
@MainActor
public final class CopiedColorWatcher {
    private let pasteboard: NSPasteboard
    private let history: ColorHistory
    private var timer: Timer?
    private var lastChange: Int
    /// Copies Pocket made itself (from the Color Picker), which aren't "copied colours".
    public var ownChanges: Set<Int> = []

    public init(history: ColorHistory, pasteboard: NSPasteboard = .general) {
        self.history = history
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    public var canRead: Bool { pasteboard.accessBehavior == .alwaysAllow }

    public func start(interval: TimeInterval = 0.4) {
        guard timer == nil else { return }
        lastChange = pasteboard.changeCount
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = interval / 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    @discardableResult
    public func check(force: Bool = false) -> ColorEntry? {
        let change = pasteboard.changeCount
        guard change != lastChange else { return nil }
        lastChange = change
        guard force || canRead, !ownChanges.contains(change) else { return nil }
        let types = Set(pasteboard.types?.map(\.rawValue) ?? [])
        guard types.isDisjoint(with: TextCleanup.privateMarkers), types.isDisjoint(with: TextCleanup.preservedTypes),
              let text = pasteboard.string(forType: .string), text.count <= 64,
              // Only codes that can't be anything else: a 2FA code "123456" or the word "decade" is hex too.
              text.contains("#") || text.contains("("),
              let color = ColorValue.parse(text) else { return nil }
        let entry = ColorEntry(color: color, code: text.trimmingCharacters(in: .whitespacesAndNewlines), copied: true)
        history.add(entry)
        return entry
    }
}

/// macOS's screen colour sampler (the eyedropper). The sampler has to be kept alive until it reports
/// back: one let go of too early leaves its full-screen window up, swallowing every click. Only one runs
/// at a time.
@MainActor
public enum ScreenColorSampler {
    private static var active: NSColorSampler?

    public static var isSampling: Bool { active != nil }

    public static func pick(_ completion: @escaping @MainActor (NSColor?) -> Void) {
        guard active == nil else { return }
        let sampler = NSColorSampler()
        active = sampler
        sampler.show { color in
            DispatchQueue.main.async {
                active = nil
                completion(color)
            }
        }
    }
}

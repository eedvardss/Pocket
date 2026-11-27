import CoreGraphics
import Foundation

/// Turns what a screenshot says into a short, readable file name such as
/// `xcode-no-such-module-alamofire-error`. Pure functions, no I/O.
public enum ScreenshotNaming {
    /// One line of recognised text, top of the image first.
    public struct Line: Codable, Equatable, Sendable {
        public var text: String
        public var confidence: Double
        /// Bounding box in normalised image coordinates, origin at the top left.
        public var box: CGRect

        public init(text: String, confidence: Double = 1, box: CGRect = .zero) {
            self.text = text
            self.confidence = confidence
            self.box = box
        }
    }

    public static let maximumWords = 6
    public static let maximumLength = 60

    // MARK: Slugs

    /// "Kļūda: No such module ‘Alamofire’" → "kluda-no-such-module-alamofire".
    /// Latvian and other accents are folded, Cyrillic is transliterated, anything else becomes a hyphen.
    public static func slug(_ text: String, maximumWords: Int = maximumWords, maximumLength: Int = maximumLength) -> String? {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        let folded = latin.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "æ", with: "ae")
            .replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "ł", with: "l")
            .lowercased()
        // Apostrophes join words ("can't" → "cant") instead of splitting them.
        let joined = folded.replacingOccurrences(of: "['’`]", with: "", options: .regularExpression)
        let words = joined.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init).filter { !$0.isEmpty }
        var kept: [String] = []
        var length = 0
        for word in words {
            if kept.count == maximumWords { break }
            let added = word.count + (kept.isEmpty ? 0 : 1)
            if length + added > maximumLength {
                // Keep at least something from a single very long word.
                if kept.isEmpty { kept.append(String(word.prefix(maximumLength))) }
                break
            }
            kept.append(word)
            length += added
        }
        return kept.isEmpty ? nil : kept.joined(separator: "-")
    }

    /// Accepts a name only if it reads as a short slug (used to check model output).
    public static func isGoodName(_ slug: String?) -> Bool {
        guard let slug, !slug.isEmpty else { return false }
        let words = slug.split(separator: "-")
        guard (2...maximumWords).contains(words.count), slug.count <= maximumLength else { return false }
        // At least one real word, not just numbers.
        guard words.contains(where: { $0.count >= 3 && $0.contains(where: \.isLetter) }) else { return false }
        let generic: Set<String> = ["screenshot", "screen-shot", "image", "picture", "untitled", "text", "screen-capture"]
        return !generic.contains(slug)
    }

    /// Filler words that make a name vague ("invoice-details", "npm-error-message").
    public static let vagueWords: Set<String> = [
        "details", "detail", "message", "messages", "info", "information", "title", "question", "comments", "content",
        "screenshot", "screen", "image", "text", "page", "view", "window", "data", "item", "items", "stuff", "thing",
    ]

    /// Whether every word of four or more letters in `name` shares its first four letters with a word in `text`.
    public static func isGrounded(_ name: String, in text: String) -> Bool {
        let source = slug(text, maximumWords: 5000, maximumLength: 200_000)?.split(separator: "-").map(String.init) ?? []
        let stems = Set(source.filter { $0.count >= 4 }.map { String($0.prefix(4)) })
        return name.split(separator: "-").allSatisfy { word in
            word.count < 4 || stems.contains(String(word.prefix(4)))
        }
    }

    /// Whether a name is specific enough: no more than one vague word.
    public static func isSpecific(_ slug: String) -> Bool {
        slug.split(separator: "-").filter { vagueWords.contains(String($0)) }.count == 0
    }

    // MARK: Fallback from the text

    /// Words that carry no meaning in a file name.
    static let stopWords: Set<String> = [
        "the", "a", "an", "of", "to", "in", "on", "at", "for", "and", "or", "is", "are", "was", "were", "be", "been",
        "with", "your", "you", "this", "that", "these", "it", "its", "by", "from", "as", "please", "here",
        // Latvian
        "ir", "un", "ar", "uz", "par", "kas", "ka", "lai", "vai", "no", "to", "ta", "tas", "sis", "si", "jus", "tu",
    ]

    /// "no" is a stop word in Latvian but matters in English errors ("no such module").
    static let keepInEnglish: Set<String> = ["no", "not", "cant", "cannot", "wont"]

    static let errorWords = [
        "error", "failed", "failure", "exception", "fatal", "cannot", "can't", "couldn't", "could not", "unable",
        "not found", "no such", "denied", "invalid", "missing", "undefined", "unexpected", "crash", "warning", "timed out",
        "kļūda", "neizdevās", "nav atrasts", "ошибка",
    ]

    /// Apps and sites worth putting first in a name when they appear in the text.
    static let knownApps: [(String, String)] = [
        ("xcode", "xcode"), ("visual studio code", "vscode"), ("vs code", "vscode"), ("terminal", "terminal"), ("github", "github"),
        ("safari", "safari"), ("chrome", "chrome"), ("firefox", "firefox"), ("figma", "figma"), ("slack", "slack"),
        ("whatsapp", "whatsapp"), ("spotify", "spotify"), ("finder", "finder"), ("system settings", "settings"),
        ("chatgpt", "chatgpt"), ("claude", "claude"), ("codex", "codex"), ("godot", "godot"), ("flutter", "flutter"),
        ("swedbank", "swedbank"), ("revolut", "revolut"), ("youtube", "youtube"), ("google", "google"), ("canvas", "canvas"),
        ("app store", "app-store"), ("testflight", "testflight"), ("docker", "docker"), ("python", "python"), ("npm", "npm"),
    ]

    /// Menu bar and window chrome that says nothing about the content.
    static let chromeWords: Set<String> = [
        "file", "edit", "view", "window", "help", "go", "history", "bookmarks", "develop", "format", "insert", "tools",
        "share", "favorites", "back", "forward", "reload", "search", "close", "cancel", "ok", "done",
    ]

    /// A readable name from the recognised text alone, or nil when the text says too little.
    /// Prefers an error message, then a heading-like line near the top, then the most wordy line.
    public static func fallbackName(lines: [Line]) -> String? {
        let usable = lines
            .map { Line(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), confidence: $0.confidence, box: $0.box) }
            .filter { $0.confidence >= 0.3 && isMeaningful($0.text) }
        guard !usable.isEmpty else { return nil }
        let allText = usable.map(\.text).joined(separator: "\n").lowercased()
        let app = knownApps.first { allText.range(of: "\\b" + NSRegularExpression.escapedPattern(for: $0.0) + "\\b", options: .regularExpression) != nil }?.1

        var phrase: String
        var isError = false
        if let error = usable.first(where: { line in errorWords.contains { line.text.lowercased().contains($0) } }) {
            phrase = error.text
            isError = true
        } else {
            phrase = bestHeading(usable) ?? usable.max { score($0.text) < score($1.text) }!.text
        }
        // Drop log prefixes ("error:", "npm ERR!", "[WARN]"): the name gets "error" at the end instead.
        let label = #"^\s*(\[?(fatal error|error|err!?|warning|warn|fatal|npm err!?|npm)\]?[:!\-]?\s+)+"#
        phrase = phrase.replacingOccurrences(of: label, with: "", options: [.regularExpression, .caseInsensitive])

        var words = contentWords(phrase)
        if let app, words.first != app { words.removeAll { $0 == app }; words.insert(app, at: 0) }
        if isError, !words.contains(where: { ["error", "failed", "warning", "exception", "crash", "kluda", "denied", "invalid"].contains($0) }) {
            words = Array(words.prefix(maximumWords - 1)) + ["error"]
        }
        // Don't end on a dangling "not" or "the" after cutting the phrase short.
        words = Array(words.prefix(maximumWords))
        while let last = words.last, words.count > 2, ["not", "no", "cant", "cannot", "with", "and"].contains(last) { words.removeLast() }
        let name = slug(words.joined(separator: " "))
        return isGoodName(name) ? name : nil
    }

    /// The final fallback: "screenshot-2026-11-26-16-37-53".
    public static func dateName(prefix: String = "screenshot", date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        return "\(prefix)-\(formatter.string(from: date))"
    }

    /// "2026-11-26" for the optional date suffix.
    public static func dateSuffix(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func isMeaningful(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter).count
        guard letters >= 3 else { return false }
        // Mostly symbols or digits: timestamps, prices, line numbers.
        guard Double(letters) / Double(max(1, text.count)) >= 0.45 else { return false }
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        // Pure menu bar: "File Edit View Window Help".
        if !words.isEmpty, words.allSatisfy({ chromeWords.contains($0) }) { return false }
        return true
    }

    /// The topmost line that reads like a title: 2–10 words, mostly letters, not just the app's name.
    static func bestHeading(_ lines: [Line]) -> String? {
        lines.prefix(6).first { line in
            let words = line.text.split(separator: " ")
            guard (2...10).contains(words.count), !line.text.hasSuffix("."), !line.text.hasSuffix(":") else { return false }
            let lowered = line.text.lowercased()
            if knownApps.contains(where: { $0.0 == lowered }) || lowered == "system settings" { return false }
            let digits = line.text.filter(\.isNumber).count
            return Double(digits) / Double(max(1, line.text.count)) < 0.35
        }?.text
    }

    static func score(_ text: String) -> Double {
        let words = contentWords(text)
        let letters = Double(text.filter(\.isLetter).count)
        let wordScore = words.count >= 2 && words.count <= 7 ? 10.0 : 0
        return wordScore + min(letters, 40) / 4 - Double(max(0, words.count - 8))
    }

    /// The meaningful words of a phrase, lowercased and folded.
    static func contentWords(_ phrase: String) -> [String] {
        guard let slug = slug(phrase, maximumWords: 40, maximumLength: 400) else { return [] }
        var seen = Set<String>()
        return slug.split(separator: "-").map(String.init).filter { word in
            if stopWords.contains(word), !keepInEnglish.contains(word) { return false }
            if word.allSatisfy(\.isNumber), word.count > 4 { return false }
            return seen.insert(word).inserted
        }
    }

    // MARK: macOS screenshot file names

    /// Whether a file name looks like one macOS gave a screenshot or screen recording
    /// ("Screenshot 2026-11-26 at 16.37.53.png", "Screen Recording … .mov", or a custom prefix).
    public static func isSystemName(_ name: String, customPrefix: String? = nil) -> Bool {
        let stem = (name as NSString).deletingPathExtension
        var prefixes = ["Screenshot", "Screen Shot", "Screen Recording", "Ekrānuzņēmums", "Ekrāna ieraksts"]
        if let customPrefix, !customPrefix.isEmpty { prefixes.insert(customPrefix, at: 0) }
        guard prefixes.contains(where: { stem.hasPrefix($0) }) else { return false }
        return captureDate(fromName: name) != nil
    }

    private static let datePattern = try! NSRegularExpression(
        pattern: #"(\d{4})-(\d{2})-(\d{2})\D+?(\d{1,2})[.:](\d{2})[.:](\d{2})(?:\s*(AM|PM|am|pm))?"#)

    /// The capture time in a macOS screenshot name, read as local time.
    public static func captureDate(fromName name: String, timeZone: TimeZone = .current) -> Date? {
        let range = NSRange(name.startIndex..., in: name)
        guard let match = datePattern.firstMatch(in: name, range: range) else { return nil }
        func part(_ i: Int) -> String? { Range(match.range(at: i), in: name).map { String(name[$0]) } }
        guard let year = part(1).flatMap(Int.init), let month = part(2).flatMap(Int.init), let day = part(3).flatMap(Int.init),
              var hour = part(4).flatMap(Int.init), let minute = part(5).flatMap(Int.init), let second = part(6).flatMap(Int.init) else { return nil }
        if let meridiem = part(7)?.uppercased() {
            if meridiem == "PM", hour < 12 { hour += 12 }
            if meridiem == "AM", hour == 12 { hour = 0 }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }

    /// "name.png" if free, otherwise "name-2.png", "name-3.png"… `exists` checks a candidate file name.
    public static func uniqueFileName(_ base: String, extension ext: String, exists: (String) -> Bool) -> String {
        let suffix = ext.isEmpty ? "" : "." + ext.lowercased()
        var candidate = base + suffix
        var index = 2
        while exists(candidate) {
            candidate = "\(base)-\(index)\(suffix)"
            index += 1
        }
        return candidate
    }
}

import CoreGraphics
import Foundation
import NaturalLanguage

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
        "screen", "image", "picture", "photo", "text", "page", "view", "window", "data", "item", "items",
        "stuff", "thing",
    ]

    /// Whether every word of four or more letters in `name` shares its first four letters with a word in `text`.
    public static func isGrounded(_ name: String, in text: String) -> Bool {
        let source = slug(text, maximumWords: 5000, maximumLength: 200_000)?.split(separator: "-").map(String.init) ?? []
        let stems = Set(source.filter { $0.count >= 4 }.map { String($0.prefix(4)) })
        return name.split(separator: "-").allSatisfy { word in
            word.count < 4 || stems.contains(String(word.prefix(4)))
        }
    }

    /// The privacy filter for a model's name. Its words may come from the model's own understanding,
    /// but numbers must appear in the screenshot's text, and people's names (found in the model's own
    /// phrase or caption) only if the text shows them. Emails never survive: "@" and dots aren't allowed in names.
    public static func isPrivacySafe(_ name: String, phrase: String, text: String) -> Bool {
        let textWords = Set(slug(text, maximumWords: 5000, maximumLength: 200_000)?.split(separator: "-").map(String.init) ?? [])
        let people = personalNames(in: phrase).subtracting(textWords)
        return name.split(separator: "-").map(String.init).allSatisfy { word in
            if word.contains(where: \.isNumber) { return textWords.contains(word) }
            return !people.contains(word)
        }
    }

    /// Whether a name just repeats something the screenshot shows as a file name, slug or short quote
    /// ("red-circle-on-blue-flag.png", 'Alamofire'), instead of saying what the screenshot is.
    public static func copiesShownText(_ name: String, text: String) -> Bool {
        let words = name.split(separator: "-").map(String.init)
        guard !words.isEmpty else { return false }
        // File names and kebab-case strings shown in the text: any two words in a row from one of them.
        let tokenPattern = try! NSRegularExpression(pattern: #"[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)+(?:\.[A-Za-z0-9]{1,5})?|[A-Za-z0-9_\-]+\.(?:png|jpe?g|gif|heic|pdf|mov|mp4|txt|md|swift|js|ts|py|json|html?|zip)\b"#)
        var pairs = Set<String>()
        for match in tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let token = slug(String(text[range]), maximumWords: 20, maximumLength: 200) else { continue }
            let parts = token.split(separator: "-").map(String.init)
            // Dates, numbers and short compounds ("2026-114", "Wi-Fi") aren't file names or slugs.
            let isFile = String(text[range]).range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression) != nil
            let lettered = parts.filter { $0.contains(where: \.isLetter) }.count
            guard isFile || lettered >= 3 || (lettered >= 2 && token.count >= 12) else { continue }
            for index in 0..<max(0, parts.count - 1) { pairs.insert(parts[index] + "-" + parts[index + 1]) }
        }
        for index in 0..<max(0, words.count - 1) where pairs.contains(words[index] + "-" + words[index + 1]) { return true }
        // A short quoted fragment that holds every meaningful word of the name.
        let quotePattern = try! NSRegularExpression(pattern: #"[‘'“"`]([^‘'“"`’”\n]{1,60})[’'”"`]"#)
        let meaningful = Set(words.filter { $0.count >= 3 })
        guard !meaningful.isEmpty else { return false }
        for match in quotePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text), let fragment = slug(String(text[range]), maximumWords: 6, maximumLength: 200) else { continue }
            let fragmentWords = Set(fragment.split(separator: "-").map(String.init))
            if fragmentWords.count <= 6, meaningful.isSubset(of: fragmentWords) { return true }
        }
        return false
    }

    /// Words for kinds of screens, allowed in a name even when the screenshot doesn't spell them out.
    static let screenKinds = ["chat", "conversation", "editor", "code", "terminal", "settings", "preferences", "browser", "website",
                              "document", "chart", "graph", "design", "photo", "error", "list", "table", "form", "map", "email",
                              "calendar", "dashboard", "video", "game", "dialog", "menu", "report", "notes", "search", "files",
                              "folder", "inbox", "invoice", "receipt", "login", "checkout", "diagram", "slides", "spreadsheet",
                              "images", "icons", "buttons", "thumbnails", "logo", "layout", "boxes", "shapes", "colours", "colors",
                              "blank", "empty", "background", "sidebar", "toolbar", "tabs", "cards", "grid", "bars", "lines"]

    /// A model's name without filler words ("screen-limits-housekeeping" → "limits-housekeeping").
    public static func dropVague(_ slug: String) -> String? {
        let words = slug.split(separator: "-").map(String.init).filter { !vagueWords.contains($0) }
        return words.isEmpty ? nil : words.joined(separator: "-")
    }

    /// Cleans a model's name: no repeated words, no dangling "and"/"of" at the ends.
    public static func tidy(_ slug: String) -> String? {
        var seen = Set<String>()
        // Articles go everywhere: "plan for a screenshot app" → "plan-for-screenshot-app".
        var words = slug.split(separator: "-").map(String.init).filter { !["a", "an", "the"].contains($0) }.filter { word in
            // "file" and "files" count as the same word.
            let key = word.hasSuffix("s") && word.count > 3 ? String(word.dropLast()) : word
            return seen.insert(key).inserted
        }
        let dangling: Set<String> = ["and", "or", "of", "with", "for", "the", "to", "in", "on", "a", "an", "from", "about",
                                     "one", "two", "three", "four", "five", "six", "several", "many", "some"]
        while let first = words.first, dangling.contains(first) { words.removeFirst() }
        while let last = words.last, dangling.contains(last) { words.removeLast() }
        return words.isEmpty ? nil : words.joined(separator: "-")
    }

    /// "T3 Code (Beta)" → "t3-code", "Google Chrome" → "google-chrome".
    public static func appSlug(_ app: String) -> String? {
        let plain = app.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
        return slug(plain, maximumWords: 3, maximumLength: 30)
    }

    /// Lowercased, folded words NaturalLanguage tags as people's names.
    static func personalNames(in text: String) -> Set<String> {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names = Set<String>()
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName, let words = slug(String(text[range]), maximumWords: 10, maximumLength: 200) {
                words.split(separator: "-").forEach { names.insert(String($0)) }
            }
            return true
        }
        return names
    }

    /// The model's caption with private identifiers taken out: email addresses, links, phone or account
    /// numbers (runs of four or more digits) and people's names, unless the recognised text shows them.
    public static func cleanCaption(_ caption: String, text: String) -> String {
        var cleaned = caption.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        cleaned = cleaned.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
        let digitRuns = try! NSRegularExpression(pattern: #"\+?\d[\d \-]{3,}\d"#)
        for match in digitRuns.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)).reversed() {
            guard let range = Range(match.range, in: cleaned) else { continue }
            if !text.contains(cleaned[range]) { cleaned.replaceSubrange(range, with: "") }
        }
        let textWords = Set(slug(text, maximumWords: 5000, maximumLength: 200_000)?.split(separator: "-").map(String.init) ?? [])
        let people = personalNames(in: cleaned).subtracting(textWords)
        if !people.isEmpty {
            cleaned = cleaned.split(separator: " ").filter { word in
                guard let folded = slug(String(word)) else { return true }
                return !folded.split(separator: "-").contains { people.contains(String($0)) }
            }.joined(separator: " ")
        }
        cleaned = cleaned.replacingOccurrences(of: #"\s+([.,;:])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(300))
    }

    /// A name from the caption's meaningful words: "A red circle on a blue background." → "red-circle-blue-background".
    public static func captionName(_ caption: String) -> String? {
        var words = contentWords(caption).filter { !vagueWords.contains($0) && !["shows", "showing", "displays", "displayed", "visible"].contains($0) }
        // Four words read as a name; a longer caption gets cut, so drop a dangling count or adjective.
        words = Array(words.prefix(4))
        let dangling: Set<String> = ["no", "one", "two", "three", "four", "five", "six", "several", "many", "various", "different", "multiple"]
        while let last = words.last, words.count > 2, dangling.contains(last) { words.removeLast() }
        let name = slug(words.joined(separator: " "))
        return isGoodName(name) && !(name ?? "").contains(where: \.isNumber) ? name : nil
    }

    /// "Figma" at 16:37 on 27 November → "figma-2026-11-27-16-37".
    public static func appName(_ app: String, date: Date, timeZone: TimeZone = .current) -> String? {
        guard let appSlug = appSlug(app) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd-HH-mm"
        return "\(appSlug)-\(formatter.string(from: date))"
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

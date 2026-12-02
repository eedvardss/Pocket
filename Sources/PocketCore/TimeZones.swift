import Foundation

/// A place and its time zone.
public struct ZoneCity: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var zone: String

    public init(name: String, zone: String) {
        self.name = name
        self.zone = zone
    }

    public var timeZone: TimeZone { TimeZone(identifier: zone) ?? .current }
}

/// Finds places by name (every city in the time zone database, plus well-known cities and abbreviations
/// that aren't in it), and reads times like "3pm", "9:30 tokyo" or "tomorrow noon in NYC".
public enum ZoneLookup {
    /// Cities and short names people use that aren't time zone names.
    static let aliases: [String: (String, String)] = [
        "san francisco": ("San Francisco", "America/Los_Angeles"), "sf": ("San Francisco", "America/Los_Angeles"),
        "la": ("Los Angeles", "America/Los_Angeles"), "seattle": ("Seattle", "America/Los_Angeles"),
        "silicon valley": ("Silicon Valley", "America/Los_Angeles"), "portland": ("Portland", "America/Los_Angeles"),
        "nyc": ("New York", "America/New_York"), "washington": ("Washington", "America/New_York"),
        "boston": ("Boston", "America/New_York"), "miami": ("Miami", "America/New_York"), "atlanta": ("Atlanta", "America/New_York"),
        "austin": ("Austin", "America/Chicago"), "dallas": ("Dallas", "America/Chicago"), "houston": ("Houston", "America/Chicago"),
        "las vegas": ("Las Vegas", "America/Los_Angeles"), "salt lake city": ("Salt Lake City", "America/Denver"),
        "montreal": ("Montreal", "America/Toronto"), "ottawa": ("Ottawa", "America/Toronto"),
        "beijing": ("Beijing", "Asia/Shanghai"), "shenzhen": ("Shenzhen", "Asia/Shanghai"),
        "mumbai": ("Mumbai", "Asia/Kolkata"), "delhi": ("Delhi", "Asia/Kolkata"), "new delhi": ("New Delhi", "Asia/Kolkata"),
        "bangalore": ("Bangalore", "Asia/Kolkata"), "bengaluru": ("Bengaluru", "Asia/Kolkata"), "india": ("India", "Asia/Kolkata"),
        "osaka": ("Osaka", "Asia/Tokyo"), "kyoto": ("Kyoto", "Asia/Tokyo"), "hong kong": ("Hong Kong", "Asia/Hong_Kong"),
        "abu dhabi": ("Abu Dhabi", "Asia/Dubai"), "tel aviv": ("Tel Aviv", "Asia/Jerusalem"),
        "milan": ("Milan", "Europe/Rome"), "barcelona": ("Barcelona", "Europe/Madrid"), "munich": ("Munich", "Europe/Berlin"),
        "frankfurt": ("Frankfurt", "Europe/Berlin"), "hamburg": ("Hamburg", "Europe/Berlin"), "zurich": ("Zurich", "Europe/Zurich"),
        "geneva": ("Geneva", "Europe/Zurich"), "edinburgh": ("Edinburgh", "Europe/London"), "manchester": ("Manchester", "Europe/London"),
        "kiev": ("Kyiv", "Europe/Kyiv"), "st petersburg": ("St Petersburg", "Europe/Moscow"), "cape town": ("Cape Town", "Africa/Johannesburg"),
        "rio": ("Rio de Janeiro", "America/Sao_Paulo"), "rio de janeiro": ("Rio de Janeiro", "America/Sao_Paulo"),
        "sao paulo": ("São Paulo", "America/Sao_Paulo"), "wellington": ("Wellington", "Pacific/Auckland"),
        "canberra": ("Canberra", "Australia/Sydney"), "utc": ("UTC", "UTC"), "gmt": ("GMT", "GMT"),
        "pst": ("Pacific Time", "America/Los_Angeles"), "pdt": ("Pacific Time", "America/Los_Angeles"),
        "mst": ("Mountain Time", "America/Denver"), "cst": ("Central Time", "America/Chicago"),
        "est": ("Eastern Time", "America/New_York"), "edt": ("Eastern Time", "America/New_York"),
        "cet": ("Central Europe", "Europe/Paris"), "cest": ("Central Europe", "Europe/Paris"),
        "eet": ("Eastern Europe", "Europe/Helsinki"), "bst": ("London", "Europe/London"),
        "ist": ("India", "Asia/Kolkata"), "jst": ("Tokyo", "Asia/Tokyo"), "kst": ("Seoul", "Asia/Seoul"),
        "aest": ("Sydney", "Australia/Sydney"), "nzst": ("Auckland", "Pacific/Auckland"),
    ]

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Every city the time zone database names ("Europe/Riga" is Riga).
    static let databaseCities: [(key: String, city: ZoneCity)] = TimeZone.knownTimeZoneIdentifiers.compactMap { identifier in
        guard identifier.contains("/"), !identifier.hasPrefix("Etc/") else { return nil }
        let name = identifier.split(separator: "/").last!.replacingOccurrences(of: "_", with: " ")
        return (fold(name), ZoneCity(name: name, zone: identifier))
    }

    /// Places whose name starts with (then contains) `query`, best first.
    public static func search(_ query: String, limit: Int = 6) -> [ZoneCity] {
        let key = fold(query)
        guard !key.isEmpty else { return [] }
        var found: [ZoneCity] = []
        if let alias = aliases[key] { found.append(ZoneCity(name: alias.0, zone: alias.1)) }
        let all = aliases.map { (key: $0.key, city: ZoneCity(name: $0.value.0, zone: $0.value.1)) } + databaseCities
        for pass in 0..<2 {
            for entry in all.sorted(by: { $0.key < $1.key }) where pass == 0 ? entry.key.hasPrefix(key) : (!entry.key.hasPrefix(key) && entry.key.contains(key)) {
                // Short abbreviations only match exactly.
                if entry.key.count <= 4, entry.key != key, aliases[entry.key] != nil { continue }
                if !found.contains(where: { $0.name == entry.city.name }) { found.append(entry.city) }
            }
        }
        // Nothing close by spelling: places a letter or two off ("tokio", "lisbonn").
        if found.isEmpty, key.count >= 4 {
            let allowed = key.count >= 7 ? 2 : 1
            var near: [(key: String, distance: Int, city: ZoneCity)] = []
            for entry in all where entry.key.count > 2 {
                let off = distance(entry.key, key)
                if off <= allowed { near.append((entry.key, off, entry.city)) }
            }
            near.sort { first, second in
                first.distance != second.distance ? first.distance < second.distance : first.key < second.key
            }
            for candidate in near where !found.contains(where: { $0.name == candidate.city.name }) {
                found.append(candidate.city)
            }
        }
        return Array(found.prefix(limit))
    }

    /// How many letters must change to turn one word into the other.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// The one place `text` names exactly, if any.
    public static func city(named text: String) -> ZoneCity? {
        let key = fold(text)
        guard !key.isEmpty else { return nil }
        if let alias = aliases[key] { return ZoneCity(name: alias.0, zone: alias.1) }
        return databaseCities.first { $0.key == key }?.city
    }

    /// A time someone typed: a clock time (or "now"), a day offset, and where that time is meant.
    public struct Query: Equatable, Sendable {
        public var hour: Int?
        public var minute: Int
        public var dayOffset: Int
        public var city: ZoneCity?
        /// Whatever words weren't a time: a place to look up.
        public var rest: String
    }

    /// Reads "3pm", "15:30", "9:30 am", "noon", "midnight", "now", with "today", "tomorrow" or "yesterday",
    /// and a place before or after ("tokyo 9am", "9am in Tokyo").
    public static func parse(_ text: String) -> Query {
        // "8.30" is how many write half past eight.
        let dotted = text.replacingOccurrences(of: #"(\d)\.(\d)"#, with: "$1:$2", options: .regularExpression)
        var words = fold(dotted).lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        var query = Query(hour: nil, minute: 0, dayOffset: 0, city: nil, rest: "")
        var timeFound = false
        var index = 0
        while index < words.count {
            let word = words[index]
            var consumed = 1
            switch word {
            case "tomorrow": query.dayOffset = 1
            case "yesterday": query.dayOffset = -1
            case "today", "at", "in", "on": break
            case "now": timeFound = true
            case "noon", "midday": query.hour = 12; timeFound = true
            case "midnight": query.hour = 0; timeFound = true
            default:
                let next = index + 1 < words.count ? words[index + 1] : nil
                if let (hour, minute, usedNext) = clock(word, next: next) {
                    query.hour = hour
                    query.minute = minute
                    timeFound = true
                    if usedNext { consumed = 2 }
                } else {
                    index += 1
                    continue
                }
            }
            words.removeSubrange(index..<(index + consumed))
        }
        let rest = words.joined(separator: " ")
        query.rest = rest
        if !rest.isEmpty, timeFound || query.dayOffset != 0 { query.city = city(named: rest) }
        return query
    }

    /// "3pm", "3", "15:30", "1530"? (no), "9:30" + "am".
    static func clock(_ word: String, next: String?) -> (Int, Int, Bool)? {
        var text = word
        var meridiem: String?
        for suffix in ["am", "pm", "a", "p"] where text.hasSuffix(suffix) && text.count > suffix.count {
            let stem = text.dropLast(suffix.count)
            if stem.last?.isNumber == true {
                meridiem = suffix.hasPrefix("a") ? "am" : "pm"
                text = String(stem)
                break
            }
        }
        var usedNext = false
        if meridiem == nil, let next, ["am", "pm", "a.m", "p.m"].contains(next) {
            meridiem = next.hasPrefix("a") ? "am" : "pm"
            usedNext = true
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let hour = Int(parts[0]), parts[0].count <= 2 else { return nil }
        let minute = parts.count == 2 ? Int(parts[1]) : 0
        guard let minute, (0..<60).contains(minute) else { return nil }
        // A lone number is only a time with am/pm ("3" alone could be anything).
        guard parts.count == 2 || meridiem != nil else { return nil }
        var hour24 = hour
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            hour24 = hour % 12 + (meridiem == "pm" ? 12 : 0)
        }
        guard (0..<24).contains(hour24) else { return nil }
        return (hour24, minute, usedNext)
    }

    /// The moment a query means: that clock time in its city (or here), on that day; now when no time.
    public static func moment(_ query: Query, now: Date = Date(), here: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = query.city?.timeZone ?? here
        let day = calendar.date(byAdding: .day, value: query.dayOffset, to: now) ?? now
        guard let hour = query.hour else { return day }
        return calendar.date(bySettingHour: hour, minute: query.minute, second: 0, of: day) ?? day
    }

    /// "+3h", "−5h 30m", or "same time" relative to `here`, at `moment`.
    public static func offset(of zone: TimeZone, from here: TimeZone = .current, at moment: Date) -> String {
        let seconds = zone.secondsFromGMT(for: moment) - here.secondsFromGMT(for: moment)
        guard seconds != 0 else { return "same time" }
        let sign = seconds > 0 ? "+" : "−"
        let hours = abs(seconds) / 3600, minutes = abs(seconds) % 3600 / 60
        return minutes == 0 ? "\(sign)\(hours)h" : "\(sign)\(hours)h \(minutes)m"
    }
}

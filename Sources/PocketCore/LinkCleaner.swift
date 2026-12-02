import AppKit

/// Takes tracking out of links: campaign tags, click IDs and share codes, and unwraps redirect links to
/// where they actually go. Everything a page needs to show the same thing (an ID, a search, a time in a
/// video) is kept.
public enum LinkCleanup {
    /// Removed from every link.
    static let trackers: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking", "mkt_tok", "vero_id",
        "vero_conv", "oly_anon_id", "oly_enc_id", "rb_clickid", "s_cid", "_gl", "igshid", "igsh", "mibextid",
        "srsltid", "wickedid", "epik", "sc_cid", "ref_src", "ref_url", "__tn__", "rcm", "trk", "trkinfo", "lipi",
        "midtoken", "midsig", "_branch_match_id", "_branch_referrer", "irclickid", "irgwc", "cmpid", "zanpid",
        "ascsubtag", "spm", "scm", "pvid", "algo_pvid", "algo_exp_id", "gs_lcrp", "sxsrf", "ved", "ei", "uact",
    ]

    /// Prefixes removed from every link (utm_source, utm_medium, pf_rd_p…).
    static let trackerPrefixes = ["utm_", "pf_rd_", "pd_rd_", "__cft__", "ga_", "hsa_", "mtm_", "pk_", "matomo_"]

    /// Removed only on these sites, where elsewhere the same name may mean something.
    static let siteTrackers: [(hosts: [String], names: Set<String>)] = [
        (["youtube.com", "youtu.be", "music.youtube.com"], ["si", "feature", "pp", "ab_channel"]),
        (["spotify.com", "spotify.link"], ["si", "context", "nd", "dlsi"]),
        (["x.com", "twitter.com"], ["s", "t", "ref_src", "ref_url"]),
        (["instagram.com"], ["igsh", "igshid", "img_index", "utm_source"]),
        (["tiktok.com"], ["_r", "_t", "is_from_webapp", "sender_device", "is_copy_url", "share_app_id", "share_item_id",
                          "share_link_id", "social_share_type", "tt_from", "u_code", "user_id", "web_id", "checksum"]),
        (["amazon.com", "amazon.de", "amazon.co.uk", "amazon.fr", "amazon.es", "amazon.it", "amazon.ca", "amazon.co.jp"],
         ["ref", "ref_", "tag", "linkcode", "linkid", "camp", "creative", "creativeasin", "content-id", "crid", "dib", "dib_tag",
          "keywords", "qid", "sprefix", "sr", "th", "psc", "smid", "_encoding", "pd_rd_w", "pd_rd_wg", "pd_rd_r", "pd_rd_i"]),
        (["linkedin.com"], ["trackingid", "refid", "eid", "otptoken", "originalsubdomain", "lipi", "trk"]),
        (["reddit.com"], ["share_id", "utm_name", "rdt", "$deep_link", "correlation_id", "ref", "ref_source"]),
        (["aliexpress.com"], ["spm", "scm", "algo_pvid", "algo_exp_id", "pdp_npi", "aff_fcid", "aff_fsk", "aff_platform", "sk", "aff_trace_key", "terminal_id"]),
        (["facebook.com"], ["rdid", "share_url", "sfnsn", "mibextid"]),
    ]

    /// Redirect links and where their real address is kept.
    static let redirects: [(host: String, path: String, parameter: String)] = [
        ("google.com", "/url", "q"), ("google.com", "/url", "url"),
        ("l.facebook.com", "/l.php", "u"), ("lm.facebook.com", "/l.php", "u"), ("l.instagram.com", "/", "u"),
        ("out.reddit.com", "", "url"), ("t.umblr.com", "/redirect", "z"), ("away.vk.com", "/away.php", "to"),
        ("slack-redir.net", "/link", "url"), ("steamcommunity.com", "/linkfilter/", "url"),
    ]

    static func matches(_ host: String, _ site: String) -> Bool {
        host == site || host.hasSuffix("." + site)
    }

    /// The link without tracking, or nil when there was none to take out.
    public static func clean(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased() else { return nil }
        // A redirect: follow it to the real address (cleaned too).
        for redirect in redirects where (host == redirect.host || host.hasSuffix("." + redirect.host) ||
                                         (redirect.host == "google.com" && host.contains("google."))) &&
            (redirect.path.isEmpty || components.path == redirect.path) {
            if let target = components.queryItems?.first(where: { $0.name == redirect.parameter })?.value,
               let inner = URL(string: target), ["http", "https"].contains(inner.scheme?.lowercased() ?? "") {
                return clean(inner) ?? inner
            }
        }
        var changed = false
        // Amazon keeps a tracker in the path: /dp/B0…/ref=sr_1_1.
        if host.contains("amazon."), let range = components.path.range(of: "/ref=") {
            components.path = String(components.path[..<range.lowerBound])
            changed = true
        }
        let siteNames = siteTrackers.filter { $0.hosts.contains { matches(host, $0) } }.reduce(into: Set<String>()) { $0.formUnion($1.names) }
        if let items = components.queryItems {
            let kept = items.filter { item in
                let name = item.name.lowercased()
                if trackers.contains(name) || siteNames.contains(name) { return false }
                return !trackerPrefixes.contains { name.hasPrefix($0) }
            }
            if kept.count != items.count {
                components.queryItems = kept.isEmpty ? nil : kept
                changed = true
            }
        }
        // Tracking in the fragment (#utm_source=…, as some newsletters do).
        if let fragment = components.fragment, fragment.contains("="),
           let parts = URLComponents(string: "x:?" + fragment)?.queryItems,
           parts.allSatisfy({ name in trackers.contains(name.name.lowercased()) || trackerPrefixes.contains { name.name.lowercased().hasPrefix($0) } }) {
            components.fragment = nil
            changed = true
        }
        guard changed, let cleaned = components.url else { return nil }
        return cleaned
    }

    /// The text with every link in it cleaned, or nil when nothing changed. Only whole links found in the
    /// text are touched; everything around them stays exactly as it was.
    public static func cleanText(_ text: String) -> String? {
        guard text.count < 100_000, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let string = text as NSString
        var result = text
        var changed = false
        // Back to front, so earlier ranges stay valid.
        for match in detector.matches(in: text, range: NSRange(location: 0, length: string.length)).reversed() {
            let original = string.substring(with: match.range)
            guard original.lowercased().hasPrefix("http"), let url = URL(string: original), let cleaned = clean(url),
                  let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: cleaned.absoluteString)
            changed = true
        }
        return changed ? result : nil
    }
}

/// Watches the clipboard and takes tracking out of copied links, the moment they're copied. Only plain
/// copies are touched (a link, or text with links in it); formatted text, files and images are left as
/// they are, and so are copies marked private (password managers).
@MainActor
public final class ClipboardLinkCleaner {
    private let pasteboard: NSPasteboard
    private var timer: Timer?
    private var lastChange: Int
    public private(set) var cleanedCount = 0

    /// Types a plain link copy may carry, besides text.
    static let linkTypes: Set<String> = [
        NSPasteboard.PasteboardType.string.rawValue, NSPasteboard.PasteboardType.URL.rawValue, "public.url-name",
        "public.utf8-plain-text", "NSStringPboardType", "Apple URL pasteboard type", "CorePasteboardFlavorType 0x75726C20",
        "CorePasteboardFlavorType 0x75726C6E", "WebURLsWithTitlesPboardType", "public.url",
    ]

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    public var isRunning: Bool { timer != nil }

    public func start(interval: TimeInterval = 0.2) {
        guard timer == nil else { return }
        lastChange = pasteboard.changeCount
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Cleans the clipboard's links if it changed since the last check. Returns whether it did.
    @discardableResult
    public func check() -> Bool {
        let change = pasteboard.changeCount
        guard change != lastChange else { return false }
        lastChange = change
        let types = Set(pasteboard.types?.map(\.rawValue) ?? [])
        // "dyn." types are macOS's own aliases of the others.
        let meaningful = types.filter { !$0.hasPrefix("dyn.") }
        guard types.isDisjoint(with: TextCleanup.privateMarkers), meaningful.isSubset(of: Self.linkTypes),
              let text = pasteboard.string(forType: .string), let cleaned = LinkCleanup.cleanText(text) else { return false }
        guard pasteboard.changeCount == change else { return false }
        let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
        let item = NSPasteboardItem()
        item.setString(cleaned, forType: .string)
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if types.contains(NSPasteboard.PasteboardType.URL.rawValue), URL(string: trimmed) != nil {
            item.setString(trimmed, forType: .URL)
            if let title { item.setString(title, forType: NSPasteboard.PasteboardType("public.url-name")) }
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        lastChange = pasteboard.changeCount
        cleanedCount += 1
        return true
    }
}

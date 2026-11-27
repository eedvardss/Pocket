import Cocoa
import PocketCore
import SwiftUI

// Four candidate designs for the Download window in the language of macOS 27 Spotlight: a floating
// glass capsule with no title bar, and rounded glass panels of rows below it. They render from a
// `DownloadDesignState`, so every state can be shown without downloading anything. None is wired in yet;
// `SpotlightPanel` is the borderless window any of them would live in (Esc closes, focus on open).

/// What the Download window is showing.
enum DownloadDesignState: Equatable {
    /// Nothing typed. `clipboardLink` is a supported link found on the clipboard, offered for pasting.
    case empty(clipboardLink: String?)
    /// A link was pasted.
    case pasted(DownloadDesignLink)
    /// Saving, 0…1.
    case downloading(DownloadDesignLink, progress: Double)
    /// Saved under this file name.
    case done(DownloadDesignLink, fileName: String)

    var link: DownloadDesignLink? {
        switch self {
        case .empty: nil
        case .pasted(let link), .downloading(let link, _), .done(let link, _): link
        }
    }
}

/// A pasted link and what a preview would know about it (title and length come from yt-dlp's metadata).
struct DownloadDesignLink: Equatable {
    var url: String
    var source: Source
    var title: String
    var duration: String
    var channel: String

    enum Source: String {
        case youtube = "YouTube", x = "X", instagram = "Instagram"

        var symbol: String {
            switch self {
            case .youtube: "play.rectangle.fill"
            case .x: "text.bubble.fill"
            case .instagram: "camera"
            }
        }

        var tint: Color {
            switch self {
            case .youtube: .red
            case .x: .primary
            case .instagram: .pink
            }
        }
    }

    /// The link without the scheme, as Spotlight would show it.
    var shortURL: String {
        url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
    }
}

// MARK: - The shared Spotlight pieces

enum SpotlightMetrics {
    static let width: CGFloat = 680
    static let barHeight: CGFloat = 62
    static let panelRadius: CGFloat = 26
    static let gap: CGFloat = 10
    static let rowHeight: CGFloat = 48
}

/// The floating glass capsule: big light placeholder, a glowing caret, a trailing symbol.
struct SpotlightBar<Leading: View, Trailing: View>: View {
    var text: String
    var placeholder = "Paste a YouTube, X or Instagram link"
    var showsCaret = true
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            leading
            if text.isEmpty, placeholder.isEmpty {
                Spacer(minLength: 0)
            } else {
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 24, weight: .regular))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.leading, showsCaret ? 6 : 0)
                } else {
                    Text(text)
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if showsCaret, text.isEmpty { GlowCaret() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            }
            trailing
        }
        .padding(.horizontal, 26)
        .frame(width: SpotlightMetrics.width, height: SpotlightMetrics.barHeight)
        .glassEffect(.regular, in: .capsule)
    }
}

extension SpotlightBar where Leading == EmptyView {
    init(text: String, placeholder: String = "Paste a YouTube, X or Instagram link", showsCaret: Bool = true,
         @ViewBuilder trailing: () -> Trailing) {
        self.init(text: text, placeholder: placeholder, showsCaret: showsCaret, leading: { EmptyView() }, trailing: trailing)
    }
}

/// Spotlight's caret: a thin bright line with a warm glow.
struct GlowCaret: View {
    var body: some View {
        Capsule()
            .fill(.white)
            .frame(width: 2.5, height: 30)
            .shadow(color: Color(red: 1, green: 0.78, blue: 0.45).opacity(0.9), radius: 6)
            .shadow(color: Color(red: 0.55, green: 0.75, blue: 1).opacity(0.6), radius: 12)
    }
}

/// A rounded glass panel under the bar.
struct SpotlightPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.vertical, 10)
            .frame(width: SpotlightMetrics.width)
            .glassEffect(.regular, in: .rect(cornerRadius: SpotlightMetrics.panelRadius))
    }
}

/// One Spotlight row: symbol, label, optional detail, ⌘ hint on the right.
struct SpotlightRow<Accessory: View>: View {
    var symbol: String
    var title: String
    var detail: String? = nil
    var shortcut: String? = nil
    var selected = false
    var tint: Color = .primary
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .regular))
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                accessory
            }
            Spacer(minLength: 12)
            if let shortcut {
                Text(shortcut)
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 22)
        .frame(minHeight: SpotlightMetrics.rowHeight)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.primary.opacity(0.09))
                    .padding(.horizontal, 8)
            }
        }
    }
}

extension SpotlightRow where Accessory == EmptyView {
    init(symbol: String, title: String, detail: String? = nil, shortcut: String? = nil, selected: Bool = false, tint: Color = .primary) {
        self.init(symbol: symbol, title: title, detail: detail, shortcut: shortcut, selected: selected, tint: tint, accessory: { EmptyView() })
    }
}

/// A thin progress line for rows.
struct SpotlightProgress: View {
    var value: Double

    var body: some View {
        Capsule()
            .fill(.primary.opacity(0.12))
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(LinearGradient(colors: [Color(hue: 0.55, saturation: 0.7, brightness: 1), Color(hue: 0.62, saturation: 0.8, brightness: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: geometry.size.width * value)
                }
            }
            .frame(maxWidth: 360)
    }
}

/// The paste suggestion shown when the clipboard already holds a supported link.
private func clipboardRow(_ link: String, shortcut: String = "⌘V") -> some View {
    SpotlightRow(symbol: "doc.on.clipboard", title: "Paste from clipboard",
                 detail: link.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression),
                 shortcut: shortcut, selected: true)
}

// MARK: - A: Pure Spotlight bar

/// A single capsule; the choices appear as Spotlight rows only once there's a link.
struct DownloadDesignA: View {
    var state: DownloadDesignState

    var body: some View {
        VStack(spacing: SpotlightMetrics.gap) {
            SpotlightBar(text: state.link?.shortURL ?? "", showsCaret: state.link == nil) {
                if let link = state.link {
                    Image(systemName: link.source.symbol).font(.system(size: 20)).foregroundStyle(link.source.tint)
                }
            } trailing: {
                Image(systemName: state.link == nil ? "link" : "arrow.down.circle")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.secondary)
            }
            switch state {
            case .empty(let clipboard):
                if let clipboard { SpotlightPanel { clipboardRow(clipboard) } }
            case .pasted:
                SpotlightPanel {
                    SpotlightRow(symbol: "film", title: "Save Video", detail: "Best quality · to Downloads", shortcut: "↩", selected: true)
                    SpotlightRow(symbol: "rectangle.on.rectangle", title: "Save Video at 1080p", detail: "Smaller file", shortcut: "⌘2")
                    SpotlightRow(symbol: "photo.on.rectangle", title: "Save Pictures", detail: "Thumbnail or post images", shortcut: "⌘3")
                    SpotlightRow(symbol: "folder", title: "Save to Folder…", detail: "Downloads", shortcut: "⌘4")
                }
            case .downloading(_, let progress):
                SpotlightPanel {
                    SpotlightRow(symbol: "arrow.down.circle", title: "Saving video…", detail: "\(Int(progress * 100))% · Esc hides, it keeps going",
                                 selected: true, tint: .accentColor) { SpotlightProgress(value: progress).padding(.top, 4) }
                }
            case .done(_, let fileName):
                SpotlightPanel {
                    SpotlightRow(symbol: "checkmark.circle.fill", title: "Saved to Downloads", detail: fileName, shortcut: "↩", selected: true, tint: .green)
                    SpotlightRow(symbol: "doc.on.doc", title: "Copy File", shortcut: "⌘C")
                }
            }
        }
    }
}

// MARK: - B: Bar and live preview card

/// After a paste, a preview card shows what the link is, with format chips and their shortcuts.
struct DownloadDesignB: View {
    var state: DownloadDesignState

    var body: some View {
        VStack(spacing: SpotlightMetrics.gap) {
            SpotlightBar(text: state.link?.shortURL ?? "", showsCaret: state.link == nil) {
                Image(systemName: state.link == nil ? "link" : "xmark.circle.fill")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.tertiary)
            }
            switch state {
            case .empty(let clipboard):
                SpotlightPanel {
                    if let clipboard { clipboardRow(clipboard) }
                    HStack(spacing: 10) {
                        ForEach([DownloadDesignLink.Source.youtube, .x, .instagram], id: \.self) { source in
                            Label(source.rawValue, systemImage: source.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Capsule().fill(.primary.opacity(0.07)))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 6)
                }
            case .pasted(let link):
                card(link) {
                    chips(selected: "Video")
                }
            case .downloading(let link, let progress):
                card(link, progress: progress) {
                    HStack {
                        Text("Saving video · \(Int(progress * 100))% · 12.4 MB of 32.6 MB")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                        Spacer()
                        Text("Esc to hide").font(.system(size: 13)).foregroundStyle(.tertiary)
                    }
                }
            case .done(let link, let fileName):
                card(link, done: true) {
                    HStack(spacing: 12) {
                        Label("Saved as \(fileName)", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                        Spacer()
                        hint("Show in Finder", "↩")
                        hint("Copy", "⌘C")
                    }
                }
            }
        }
    }

    private func card<Footer: View>(_ link: DownloadDesignLink, progress: Double? = nil, done: Bool = false,
                                    @ViewBuilder footer: () -> Footer) -> some View {
        SpotlightPanel {
            HStack(alignment: .top, spacing: 18) {
                SyntheticThumbnail(done: done, progress: progress)
                    .frame(width: 196, height: 110)
                VStack(alignment: .leading, spacing: 6) {
                    Text(link.title)
                        .font(.system(size: 18, weight: .semibold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Image(systemName: link.source.symbol).foregroundStyle(link.source.tint)
                        Text("\(link.source.rawValue) · \(link.channel) · \(link.duration)")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            footer()
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 6)
        }
    }

    private func chips(selected: String) -> some View {
        HStack(spacing: 8) {
            ForEach([("Video", "⌘1", "film"), ("Audio", "⌘2", "waveform"), ("Pictures", "⌘3", "photo")], id: \.0) { title, key, symbol in
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                    Text(title)
                    Text(key).foregroundStyle(.tertiary)
                }
                .font(.system(size: 13.5, weight: .medium))
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(Capsule().fill(title == selected ? Color.accentColor.opacity(0.28) : .primary.opacity(0.07)))
                .overlay(Capsule().strokeBorder(title == selected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1))
            }
            Menu("Best quality") {}
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()
            Spacer()
            hint("Save", "↩")
        }
    }

    private func hint(_ title: String, _ key: String) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Text(key).foregroundStyle(.tertiary)
        }
        .font(.system(size: 13.5, weight: .medium))
    }
}

/// A stand-in video thumbnail (no real image is fetched in the mockups).
struct SyntheticThumbnail: View {
    var done = false
    var progress: Double?

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(LinearGradient(colors: [Color(hue: 0.33, saturation: 0.45, brightness: 0.55), Color(hue: 0.12, saturation: 0.5, brightness: 0.8)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Image(systemName: done ? "checkmark.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white.opacity(0.92), done ? Color.green : .black.opacity(0.25))
            }
            .overlay(alignment: .bottomTrailing) {
                Text("4:12")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(8)
            }
            .overlay(alignment: .bottom) {
                if let progress {
                    SpotlightProgress(value: progress).padding(.horizontal, 10).padding(.bottom, 4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - C: Minimal inline

/// Everything happens inside the capsule: the link becomes a chip, the arrow becomes a progress ring,
/// then a tick that shows the file in Finder.
struct DownloadDesignC: View {
    var state: DownloadDesignState

    var body: some View {
        VStack(spacing: SpotlightMetrics.gap) {
            capsule
            // A whisper of a hint line under the bar, not a panel.
            Text(hintText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: 26)
                .glassEffect(.regular, in: .capsule)
        }
    }

    private var hintText: String {
        switch state {
        case .empty(let clipboard): clipboard == nil ? "Paste a link · Esc closes" : "⌘V pastes the link on your clipboard"
        case .pasted: "↩ Save video · ⌘P pictures · ⌘, quality"
        case .downloading: "Esc hides · it keeps saving"
        case .done: "↩ Show in Finder · ⌘C copy file"
        }
    }

    @ViewBuilder private var capsule: some View {
        switch state {
        case .empty:
            SpotlightBar(text: "") {
                keycap("⌘V")
            }
        case .pasted(let link):
            SpotlightBar(text: "", placeholder: "", showsCaret: false) {
                linkChip(link)
            } trailing: {
                formatToken("Video · Best")
                actionCircle(symbol: "arrow.down", fill: .accentColor)
            }
        case .downloading(let link, let progress):
            SpotlightBar(text: "", placeholder: "", showsCaret: false) {
                linkChip(link).opacity(0.7)
            } trailing: {
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                ProgressRing(value: progress)
            }
        case .done(_, let fileName):
            SpotlightBar(text: "", placeholder: "", showsCaret: false) {
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill").foregroundStyle(.secondary)
                    Text(fileName).font(.system(size: 18, weight: .medium)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    Text("in Downloads").font(.system(size: 15)).foregroundStyle(.tertiary)
                }
            } trailing: {
                actionCircle(symbol: "checkmark", fill: .green)
            }
        }
    }

    private func linkChip(_ link: DownloadDesignLink) -> some View {
        HStack(spacing: 8) {
            Image(systemName: link.source.symbol).foregroundStyle(link.source.tint)
            Text(link.title).lineLimit(1).truncationMode(.tail)
            Text(link.duration).foregroundStyle(.tertiary)
        }
        .font(.system(size: 16, weight: .medium))
        .padding(.horizontal, 14)
        .frame(height: 38)
        .frame(maxWidth: 440, alignment: .leading)
        .background(Capsule().fill(.primary.opacity(0.08)))
        .layoutPriority(1)
    }

    private func formatToken(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Capsule().strokeBorder(.primary.opacity(0.15)))
        .fixedSize()
    }

    private func actionCircle(symbol: String, fill: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(fill.gradient))
            .shadow(color: fill.opacity(0.45), radius: 8)
    }

    private func keycap(_ key: String) -> some View {
        Text(key)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.15)))
    }
}

struct ProgressRing: View {
    var value: Double

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.12), lineWidth: 4)
            Circle()
                .trim(from: 0, to: value)
                .stroke(AngularGradient(colors: [Color(hue: 0.55, saturation: 0.7, brightness: 1), Color(hue: 0.65, saturation: 0.8, brightness: 1)],
                                        center: .center), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "stop.fill").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .frame(width: 34, height: 34)
    }
}

// MARK: - D: Bar and recent downloads

/// The panel is a Spotlight list of recent downloads; a new one joins the top with its progress.
struct DownloadDesignD: View {
    var state: DownloadDesignState

    static let recents: [(String, String, String, String)] = [
        ("film", "Garden timelapse, spring", "YouTube · 48 MB · Yesterday", "⌘2"),
        ("photo.on.rectangle", "Three photos from a post", "Instagram · 3 images · Monday", "⌘3"),
        ("film", "Keynote highlights in 10 minutes", "YouTube · 112 MB · 24 Nov", "⌘4"),
        ("waveform", "Lecture recording", "X · 18 MB · 21 Nov", "⌘5"),
    ]

    var body: some View {
        VStack(spacing: SpotlightMetrics.gap) {
            SpotlightBar(text: state.link?.shortURL ?? "", showsCaret: state.link == nil) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.secondary)
            }
            SpotlightPanel {
                switch state {
                case .empty(let clipboard):
                    if let clipboard { clipboardRow(clipboard, shortcut: "⌘V") }
                    sectionTitle("Recent")
                    recentRows(dropFirst: 0)
                case .pasted(let link):
                    SpotlightRow(symbol: link.source.symbol, title: "Save “\(link.title)”", detail: "Video · Best quality · to Downloads",
                                 shortcut: "↩", selected: true, tint: link.source.tint)
                    sectionTitle("Recent")
                    recentRows(dropFirst: 1)
                case .downloading(let link, let progress):
                    SpotlightRow(symbol: link.source.symbol, title: link.title, detail: "Saving · \(Int(progress * 100))% · 12.4 of 32.6 MB",
                                 shortcut: "⌘1", selected: true, tint: link.source.tint) {
                        SpotlightProgress(value: progress).padding(.top, 4)
                    }
                    sectionTitle("Recent")
                    recentRows(dropFirst: 1)
                case .done(let link, let fileName):
                    SpotlightRow(symbol: "checkmark.circle.fill", title: fileName, detail: "\(link.source.rawValue) · 32.6 MB · Just now · ↩ Show in Finder",
                                 shortcut: "⌘1", selected: true, tint: .green)
                    sectionTitle("Recent")
                    recentRows(dropFirst: 1)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    @ViewBuilder private func recentRows(dropFirst: Int) -> some View {
        ForEach(Array(Self.recents.dropLast(dropFirst).enumerated()), id: \.offset) { index, item in
            SpotlightRow(symbol: item.0, title: item.1, detail: item.2, shortcut: dropFirst == 0 ? "⌘\(index + 1)" : item.3)
        }
    }
}

// MARK: - The window they would live in

/// A borderless floating panel like Spotlight's: no title bar, transparent around the glass, takes focus
/// when shown, Esc closes. Not used yet: the current Download window stays the default.
final class SpotlightPanelWindow: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        isMovableByWindowBackground = true
        hidesOnDeactivate = true
        center()
        setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY + (screen?.frame.height ?? 800) * 0.18))
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { close() }
}

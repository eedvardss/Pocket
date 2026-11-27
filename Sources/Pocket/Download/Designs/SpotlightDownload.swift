import Cocoa
import SwiftUI

// The Download window redesigned in the language of macOS 27 Spotlight: a tall floating capsule and a
// rounded panel of rows below it, both heavy dark glass (a behind-window blur with a near-opaque tint),
// a bright hairline rim and a deep soft shadow. Proportions are measured from Spotlight itself.
// Rendered from a `SpotlightDownloadState`, so every state can be shown without downloading. Not wired in
// yet: the current Download window stays the default.

enum SpotlightDownloadState: Equatable {
    /// Nothing pasted. `clipboardLink` is a supported link found on the clipboard, offered for pasting.
    case empty(clipboardLink: String?)
    case pasted(SpotlightDownloadItem)
    /// Saving, 0…1.
    case downloading(SpotlightDownloadItem, progress: Double)
    case done(SpotlightDownloadItem)
}

struct SpotlightDownloadItem: Equatable {
    var url: String
    var title: String
    var fileName: String
    var source: String

    var shortURL: String {
        url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
    }
}

/// A recent download, for the list shown before anything is pasted.
struct SpotlightRecent: Equatable {
    var symbol: String
    var title: String
    var detail: String
}

/// Spotlight's measurements (points), from a macOS 27 screenshot.
enum Spot {
    static let width: CGFloat = 640
    static let barHeight: CGFloat = 86
    static let gap: CGFloat = 11
    static let panelRadius: CGFloat = 30
    static let rowHeight: CGFloat = 48
    static let sidePadding: CGFloat = 38
    static let iconColumn: CGFloat = 40
    static let labelColumn: CGFloat = 82
    static let barFont: CGFloat = 23
    static let rowFont: CGFloat = 17
    static let iconSize: CGFloat = 21
}

// MARK: - Glass

/// The system's behind-window blur, shaped by a stretchable mask so the window server clips it exactly.
struct BehindWindowBlur: NSViewRepresentable {
    var cornerRadius: CGFloat
    var dark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = dark ? .hudWindow : .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
        view.appearance = NSAppearance(named: dark ? .vibrantDark : .vibrantLight)
        view.maskImage = Self.mask(cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.maskImage = Self.mask(cornerRadius)
    }

    static func mask(_ radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// For rendering the design offscreen (previews and design images): an already-blurred copy of what's
/// behind, in the coordinates of the `spotlightCanvas` space. The surfaces show their part of it in place
/// of the system's behind-window blur, which only exists for windows on screen.
struct SpotlightMockBackdrop {
    var blurred: Image
    var size: CGSize
}

private struct SpotlightMockBackdropKey: EnvironmentKey {
    static let defaultValue: SpotlightMockBackdrop? = nil
}

extension EnvironmentValues {
    var spotlightMockBackdrop: SpotlightMockBackdrop? {
        get { self[SpotlightMockBackdropKey.self] }
        set { self[SpotlightMockBackdropKey.self] = newValue }
    }
}

/// Spotlight's surface: heavy blur, a near-opaque tint that is deepest at the top, a hairline rim that
/// catches light along the top edge, and a deep soft shadow.
struct SpotlightSurface: ViewModifier {
    var cornerRadius: CGFloat
    /// Dark-mode tint opacity at the top and bottom. Measured on Spotlight: the bar runs from about #03 at
    /// the top to #19 at the bottom, the panel sits around #12–#25.
    var darkTint: (top: Double, bottom: Double)
    @Environment(\.colorScheme) private var scheme
    @Environment(\.spotlightMockBackdrop) private var mock

    private func tint(dark: Bool) -> [Color] {
        dark ? [Color.black.opacity(darkTint.top), Color.black.opacity(darkTint.bottom)] : [Color.white.opacity(0.78), Color.white.opacity(0.64)]
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = scheme == .dark
        return content
            .background {
                ZStack {
                    if let mock {
                        GeometryReader { geometry in
                            let frame = geometry.frame(in: .named("spotlightCanvas"))
                            mock.blurred
                                .resizable()
                                .frame(width: mock.size.width, height: mock.size.height)
                                .position(x: mock.size.width / 2 - frame.minX, y: mock.size.height / 2 - frame.minY)
                        }
                    } else {
                        BehindWindowBlur(cornerRadius: cornerRadius, dark: dark)
                    }
                    shape.fill(LinearGradient(colors: tint(dark: dark), startPoint: .top, endPoint: .bottom))
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(dark ? 0.55 : 0.20), radius: 34, y: 18)
                .shadow(color: .black.opacity(dark ? 0.35 : 0.10), radius: 3, y: 1)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(
                    colors: dark ? [.white.opacity(0.32), .white.opacity(0.09), .white.opacity(0.18)]
                                 : [.white.opacity(0.95), .black.opacity(0.07), .black.opacity(0.12)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
    }
}

extension View {
    func spotlightSurface(cornerRadius: CGFloat, darkTint: (top: Double, bottom: Double) = (0.48, 0.36)) -> some View {
        modifier(SpotlightSurface(cornerRadius: cornerRadius, darkTint: darkTint))
    }
}

// MARK: - Pieces

/// Spotlight's caret: a thin bright bar with a warm and cool glow.
struct SpotlightCaret: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Capsule()
            .fill(scheme == .dark ? Color.white : Color.black.opacity(0.85))
            .frame(width: 2.5, height: 26)
            .shadow(color: Color(red: 1, green: 0.76, blue: 0.42).opacity(scheme == .dark ? 0.9 : 0.5), radius: 5, x: -1)
            .shadow(color: Color(red: 0.5, green: 0.72, blue: 1).opacity(scheme == .dark ? 0.6 : 0.35), radius: 10, x: 1)
    }
}

/// The trailing control of the bar.
enum SpotlightTrailing: Equatable {
    case none, download, progress(Double), done
}

struct SpotlightDownloadBar: View {
    /// What's typed; empty shows the placeholder and caret.
    var text: String
    /// A monochrome symbol before the text (the link's kind).
    var leadingSymbol: String?
    var trailing: SpotlightTrailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            if let leadingSymbol {
                Image(systemName: leadingSymbol)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
            }
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text("Paste a link to download")
                        .font(.system(size: Spot.barFont, weight: .regular))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    SpotlightCaret().offset(x: -1)
                } else {
                    Text(text)
                        .font(.system(size: Spot.barFont, weight: .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailingView
        }
        .padding(.horizontal, Spot.sidePadding)
        .frame(width: Spot.width, height: Spot.barHeight)
        // The bar is darker than the panel and lightens toward its bottom edge, as in Spotlight.
        .spotlightSurface(cornerRadius: Spot.barHeight / 2, darkTint: (0.95, 0.45))
    }

    @ViewBuilder private var trailingView: some View {
        switch trailing {
        case .none:
            EmptyView()
        case .download:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 30, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(scheme == .dark ? Color.black.opacity(0.85) : Color.white,
                                 scheme == .dark ? Color.white : Color.black.opacity(0.85))
                .shadow(color: scheme == .dark ? .white.opacity(0.18) : .black.opacity(0.15), radius: 8)
        case .progress(let value):
            ZStack {
                Circle().stroke(.primary.opacity(0.16), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: value)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 28, height: 28)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 30, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color.green)
        }
    }
}

/// One Spotlight row: symbol, title, optional detail, a ⌘ hint at the right.
struct SpotlightDownloadRow<Accessory: View>: View {
    var symbol: String
    var title: String
    var detail: String?
    var shortcut: String?
    var selected = false
    var symbolTint: Color?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: Spot.iconSize, weight: .regular))
                .foregroundStyle(symbolTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
                .frame(width: Spot.labelColumn - Spot.iconColumn + 4, alignment: .leading)
                .padding(.leading, Spot.iconColumn - 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: Spot.rowFont, weight: .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                accessory
            }
            Spacer(minLength: 12)
            if let shortcut {
                Text(shortcut)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, Spot.sidePadding)
            }
        }
        .frame(height: Spot.rowHeight)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.primary.opacity(0.13))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 1)
            }
        }
    }
}

extension SpotlightDownloadRow where Accessory == EmptyView {
    init(symbol: String, title: String, detail: String? = nil, shortcut: String? = nil, selected: Bool = false, symbolTint: Color? = nil) {
        self.init(symbol: symbol, title: title, detail: detail, shortcut: shortcut, selected: selected, symbolTint: symbolTint,
                  accessory: { EmptyView() })
    }
}

struct SpotlightDownloadPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.vertical, 12)
            .frame(width: Spot.width)
            .spotlightSurface(cornerRadius: Spot.panelRadius)
    }
}

struct SpotlightSectionTitle: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Spot.iconColumn - 4)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

struct SpotlightProgressLine: View {
    var value: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.15))
                Capsule().fill(.primary).frame(width: geometry.size.width * value)
            }
        }
        .frame(width: 300, height: 4)
        .padding(.top, 5)
    }
}

// MARK: - The design

/// Download as Spotlight: a bar for the link, the choices as rows once a link is pasted, recent downloads
/// before that.
struct SpotlightDownloadView: View {
    var state: SpotlightDownloadState
    var recents: [SpotlightRecent]

    var body: some View {
        VStack(spacing: Spot.gap) {
            bar
            panel
        }
        // Room for the soft shadow to fade out fully inside the transparent window.
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .padding(.bottom, 110)
    }

    @ViewBuilder private var bar: some View {
        switch state {
        case .empty:
            SpotlightDownloadBar(text: "", leadingSymbol: nil, trailing: .none)
        case .pasted(let item):
            SpotlightDownloadBar(text: item.shortURL, leadingSymbol: "link", trailing: .download)
        case .downloading(let item, let progress):
            SpotlightDownloadBar(text: item.title, leadingSymbol: "play.rectangle", trailing: .progress(progress))
        case .done(let item):
            SpotlightDownloadBar(text: item.fileName, leadingSymbol: "film", trailing: .done)
        }
    }

    @ViewBuilder private var panel: some View {
        switch state {
        case .empty(let clipboard):
            SpotlightDownloadPanel {
                if let clipboard {
                    SpotlightDownloadRow(symbol: "doc.on.clipboard", title: "Paste Link",
                                         detail: clipboard.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression),
                                         shortcut: "⌘V", selected: true)
                }
                SpotlightSectionTitle(title: "Recent Downloads")
                ForEach(Array(recents.prefix(4).enumerated()), id: \.offset) { index, recent in
                    SpotlightDownloadRow(symbol: recent.symbol, title: recent.title, detail: recent.detail, shortcut: "⌘\(index + 1)")
                }
            }
        case .pasted(let item):
            SpotlightDownloadPanel {
                SpotlightDownloadRow(symbol: "film", title: "Download Video", detail: "Best quality", shortcut: "↩", selected: true)
                SpotlightDownloadRow(symbol: "film.stack", title: "Download Video", detail: "1080p", shortcut: "⌘2")
                SpotlightDownloadRow(symbol: "photo.on.rectangle", title: item.source == "YouTube" ? "Download Thumbnail" : "Download Pictures",
                                     detail: item.source == "YouTube" ? "Largest size" : "All images in the post", shortcut: "⌘3")
                SpotlightDownloadRow(symbol: "folder", title: "Save To", detail: "Downloads", shortcut: "⌘4")
            }
        case .downloading(_, let progress):
            SpotlightDownloadPanel {
                SpotlightDownloadRow(symbol: "arrow.down.circle", title: "Downloading", detail: "\(Int(progress * 100))% · 12.4 of 32.6 MB",
                                     selected: true) {
                    SpotlightProgressLine(value: progress)
                }
                SpotlightDownloadRow(symbol: "eye.slash", title: "Hide", detail: "keeps downloading", shortcut: "esc")
                SpotlightDownloadRow(symbol: "xmark.circle", title: "Cancel Download", shortcut: "⌘.")
            }
        case .done:
            SpotlightDownloadPanel {
                SpotlightDownloadRow(symbol: "folder", title: "Show in Finder", detail: "Downloads", shortcut: "↩", selected: true)
                SpotlightDownloadRow(symbol: "play.circle", title: "Open", shortcut: "⌘O")
                SpotlightDownloadRow(symbol: "doc.on.doc", title: "Copy File", shortcut: "⌘C")
            }
        }
    }
}

// MARK: - The window

/// A borderless floating panel like Spotlight's: no title bar, transparent around the glass, takes key
/// focus when shown, Esc closes.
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
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { close() }
}

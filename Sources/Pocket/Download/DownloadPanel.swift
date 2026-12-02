import Cocoa
import PocketCore
import SwiftUI

@MainActor
final class DownloadModel: ObservableObject {
    enum Phase: Equatable {
        case editing
        case downloading(kind: DownloadKind, title: String?, fraction: Double?)
        case done(URL)
        case failed(String)
    }

    /// A row in the panel and what choosing it does.
    struct Row: Identifiable {
        var id: String { title + (detail ?? "") }
        var symbol: String
        var title: String
        var detail: String?
        /// Replaces the ⌘ number hint (Paste Link is always ⌘V).
        var fixedHint: String?
        var tint: Color?
        var action: (() -> Void)?
    }

    @Published var link = "" {
        didSet {
            guard link != oldValue else { return }
            if case .failed = phase { phase = .editing }
            selection = 0
        }
    }
    @Published private(set) var phase: Phase = .editing
    @Published var selection = 0
    @Published var folder: URL {
        didSet { UserDefaults.standard.set(folder.path, forKey: "downloadFolder") }
    }
    /// The clipboard holds something that looks like a link (checked without reading it).
    @Published private(set) var clipboardHasLink = false
    @Published private(set) var recents: [URL] = []
    /// Bumped to put the cursor back in the link field.
    @Published private(set) var focusRequest = 0

    /// Called when a download finishes while the window is hidden.
    var finishedInBackground: (URL) -> Void = { Dialogs.reveal([$0]) }
    /// Called when a download fails while the window is hidden.
    var failedInBackground: () -> Void = {}
    var isShowing: () -> Bool = { true }

    private var job: DownloadJob?
    private(set) var lastKind = DownloadKind.video
    private static let recentsKey = "downloadRecents"
    static let recentsLimit = 4

    init() {
        folder = UserDefaults.standard.string(forKey: "downloadFolder").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        loadRecents()
    }

    // MARK: Reading the state

    var trimmedLink: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }

    var validLink: String? { try? DownloadRequest.validatedLink(link) }

    var isYouTube: Bool {
        guard let host = validLink.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return false }
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    var shortLink: String {
        trimmedLink.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
    }

    /// Which of the window's shapes is showing, for animating between them.
    var stage: String {
        switch phase {
        case .editing: trimmedLink.isEmpty ? "empty" : "link"
        case .downloading: "downloading"
        case .done: "done"
        case .failed: "failed"
        }
    }

    var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    var rows: [Row] {
        switch phase {
        case .downloading:
            return []
        case .done(let url):
            return [
                Row(symbol: "folder", title: "Show in Finder", action: { Dialogs.reveal([url]) }),
                Row(symbol: "play.circle", title: "Open", action: { NSWorkspace.shared.open(url) }),
            ]
        case .failed(let message):
            return [Row(symbol: "exclamationmark.triangle", title: "Try Again", detail: message,
                        action: { [weak self] in self.map { $0.download($0.lastKind) } })]
        case .editing:
            if trimmedLink.isEmpty {
                var rows: [Row] = []
                if clipboardHasLink {
                    rows.append(Row(symbol: "doc.on.clipboard", title: "Paste Link", fixedHint: "⌘V",
                                    action: { [weak self] in self?.pasteFromClipboard() }))
                }
                rows += recents.map { url in
                    Row(symbol: Self.symbol(for: url), title: DownloadProgress.title(fromFileName: url.lastPathComponent),
                        action: { Dialogs.reveal([url]) })
                }
                return rows
            }
            guard validLink != nil else {
                return [Row(symbol: "exclamationmark.circle", title: "Paste a YouTube, X, or Instagram link", tint: .secondary)]
            }
            return [
                Row(symbol: "film", title: "Download Video", action: { [weak self] in self?.download(.video) }),
                Row(symbol: "photo.on.rectangle", title: isYouTube ? "Download Thumbnail" : "Download Pictures",
                    action: { [weak self] in self?.download(.pictures) }),
                Row(symbol: "folder", title: "Save To", detail: folder.lastPathComponent,
                    action: { [weak self] in self?.chooseFolder() }),
            ]
        }
    }

    /// The hint shown at the right of row `index`.
    func hint(_ index: Int) -> String? {
        let all = rows
        guard all.indices.contains(index), all[index].action != nil else { return nil }
        if index == selection { return "↩" }
        if let fixed = all[index].fixedHint { return fixed }
        // Number the rows that aren't Paste Link.
        let numbered = all.prefix(index + 1).filter { $0.fixedHint == nil }.count
        return "⌘\(numbered)"
    }

    static func symbol(for url: URL) -> String {
        if url.hasDirectoryPath { return "folder" }
        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "webm", "mkv", "m4v": return "film"
        case "png", "jpg", "jpeg", "webp", "gif", "heic": return "photo"
        default: return "doc"
        }
    }

    // MARK: Keys

    func handle(_ key: SpotlightKey) -> Bool {
        let all = rows
        switch key {
        case .up, .down:
            guard !all.isEmpty else { return false }
            let step = key == .down ? 1 : -1
            selection = min(all.count - 1, max(0, selection + step))
            return true
        case .enter:
            guard all.indices.contains(selection), let action = all[selection].action else { return false }
            action()
            return true
        case .command("."):
            guard isDownloading else { return false }
            cancel()
            return true
        case .command("v"):
            // A new link after a finished or failed one starts over; the field does the pasting.
            if case .done = phase { startOver() }
            return false
        case .command(let character):
            guard let number = Int(character), number >= 1 else { return false }
            let numbered = all.filter { $0.fixedHint == nil }
            guard numbered.indices.contains(number - 1), let action = numbered[number - 1].action else { return false }
            action()
            return true
        case .escape, .typed, .backspace:
            return false
        }
    }

    // MARK: Doing

    /// Called each time the window opens.
    func prepare() {
        if case .done = phase { startOver() }
        loadRecents()
        clipboardHasLink = false
        // Detecting a pattern doesn't read the clipboard, so macOS doesn't ask for permission.
        Task {
            let found = (try? await NSPasteboard.general.detectedPatterns(for: [\.probableWebURL]))?.contains(\.probableWebURL) ?? false
            clipboardHasLink = found
        }
        focusRequest += 1
    }

    func startOver() {
        phase = .editing
        link = ""
        selection = 0
        focusRequest += 1
    }

    func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        focusRequest += 1
    }

    func chooseFolder() {
        if let picked = Dialogs.pickFolder() { folder = picked }
        focusRequest += 1
    }

    func download(_ kind: DownloadKind) {
        guard !isDownloading, let url = validLink else { return }
        let request = DownloadRequest(url: url, directory: folder.path, kind: kind, quality: .best,
                                      ffmpeg: Tools.ffmpeg?.path, node: Tools.node?.path)
        let job = DownloadJob()
        self.job = job
        lastKind = kind
        phase = .downloading(kind: kind, title: nil, fraction: nil)
        Task {
            do {
                let saved = try await job.run(request) { report in
                    Task { @MainActor [weak self] in
                        guard let self, self.job === job, case .downloading(let kind, let title, _) = self.phase else { return }
                        self.phase = .downloading(kind: kind, title: report.title ?? title, fraction: report.fraction)
                    }
                }
                guard self.job === job else { return }
                self.job = nil
                remember(saved)
                if isShowing() {
                    phase = .done(saved)
                    selection = 0
                } else {
                    startOver()
                    finishedInBackground(saved)
                }
            } catch is CancellationError {
                if self.job === job { self.job = nil }
            } catch {
                guard self.job === job else { return }
                self.job = nil
                phase = .failed(describe(error))
                selection = 0
                if !isShowing() { failedInBackground() }
            }
        }
    }

    func cancel() {
        job?.cancel()
        job = nil
        phase = .editing
        focusRequest += 1
    }

    // MARK: Recents

    private func loadRecents() {
        let paths = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
        recents = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func remember(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(Self.recentsLimit)), forKey: Self.recentsKey)
        loadRecents()
    }

    #if DEBUG
    /// Shows a state without downloading (tests and design renders).
    func preview(link: String = "", phase: Phase = .editing, recents: [URL] = [], clipboardHasLink: Bool = false, selection: Int = 0) {
        self.link = link
        self.phase = phase
        self.recents = recents
        self.clipboardHasLink = clipboardHasLink
        self.selection = selection
    }
    #endif
}

// MARK: - View

/// Download as Spotlight: a bar for the link and, below it, what you can do with it.
struct DownloadView: View {
    @ObservedObject var model: DownloadModel
    @FocusState private var linkFocused: Bool

    var body: some View {
        let rows = model.rows
        VStack(spacing: Spot.gap) {
            bar(panelBelow: !rows.isEmpty)
            if !rows.isEmpty {
                SpotlightList {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        Group {
                            if model.trimmedLink.isEmpty, model.phase == .editing, index == (model.clipboardHasLink ? 1 : 0) {
                                SpotlightSectionTitle(title: "Recent")
                            }
                            rowView(row, index)
                        }
                        .spotlightTransition(.row)
                    }
                }
                .spotlightTransition(.panel)
            }
        }
        // Pasting, downloading and finishing morph from one state into the next.
        .spotlightMotion(model.stage)
        .spotlightMotion(rows.map(\.id))
        .spotlightMotion(model.selection)
        .onAppear { linkFocused = true }
        .onChange(of: model.focusRequest) { linkFocused = true }
    }

    private func rowView(_ row: DownloadModel.Row, _ index: Int) -> some View {
        SpotlightRow(symbol: row.symbol, title: row.title, detail: row.detail, hint: model.hint(index),
                     selected: row.action != nil && index == model.selection, tint: row.tint,
                     action: row.action, hover: row.action == nil ? nil : { model.selection = index })
    }

    /// One capsule for every state; what's inside it cross-fades.
    private func bar(panelBelow: Bool) -> some View {
        SpotlightBar(symbol: barSymbol, panelBelow: panelBelow) {
            ZStack(alignment: .leading) {
                switch model.phase {
                case .editing, .failed:
                    // Links are a little smaller than titles so long ones fit.
                    SpotlightField(placeholder: "Paste a link to download", text: $model.link,
                                   size: model.trimmedLink.isEmpty ? Spot.barFont : 19, focused: $linkFocused, onSubmit: {})
                        .spotlightTransition(.swap)
                case .downloading(_, let title, _):
                    SpotlightBarText(text: title ?? model.shortLink, size: title == nil ? 19 : Spot.barFont)
                        .id("downloading-\(title ?? "")")
                        .spotlightTransition(.swap)
                case .done(let url):
                    SpotlightBarText(text: DownloadProgress.title(fromFileName: url.lastPathComponent))
                        .spotlightTransition(.swap)
                }
            }
        } trailing: {
            ZStack {
                switch model.phase {
                case .failed:
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                        .spotlightTransition(.swap)
                case .editing:
                    if model.validLink != nil {
                        SpotlightBarButton(symbol: "arrow.down.circle.fill", help: "Download Video") { model.download(.video) }
                            .spotlightTransition(.swap)
                    }
                case .downloading(_, _, let fraction):
                    SpotlightRing(fraction: fraction, cancel: model.cancel)
                        .spotlightTransition(.swap)
                case .done:
                    SpotlightDoneMark()
                        .spotlightTransition(.swap)
                }
            }
        }
    }

    private var barSymbol: String? {
        switch model.phase {
        case .editing, .failed: model.trimmedLink.isEmpty ? nil : "link"
        case .downloading(let kind, _, _): kind == .video ? "play.rectangle" : "photo"
        case .done(let url): DownloadModel.symbol(for: url)
        }
    }
}

// MARK: - Window

final class DownloadPanel: SpotlightPanel {
    let model = DownloadModel()

    init() {
        super.init(DownloadView(model: model))
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
        model.isShowing = { [weak self] in self?.isVisible ?? false }
        model.failedInBackground = { [weak self] in self?.present() }
    }

    override func present() {
        model.prepare()
        super.present()
    }
}

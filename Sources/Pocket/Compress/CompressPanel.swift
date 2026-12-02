import Cocoa
import PocketCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CompressModel: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published var selection = 0
    @Published private(set) var busy = false
    /// 0…1 while compressing.
    @Published private(set) var progress: Double?
    @Published private(set) var results: [CompressionResult] = []
    @Published private(set) var failures: [(file: URL, message: String)] = []
    @Published var dropping = false
    private var job: Task<Void, Never>?

    var finished: Bool { !results.isEmpty || !failures.isEmpty }
    /// Measured once when files are chosen (a big folder takes a moment), not on every redraw.
    @Published private(set) var totalSize: Int64 = 0
    private var zipProcess: Process?
    var saved: Int64 { results.reduce(0) { $0 + $1.saved } }
    /// Anything that can be made smaller in its own format (the rest can only be zipped).
    var hasMedia: Bool { files.contains { CompressionKind.of($0) != .other } }

    static func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    static func symbol(for url: URL) -> String {
        switch CompressionKind.of(url) {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .video: "film"
        case .audio: "waveform"
        case .other: (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "folder" : "doc"
        }
    }

    var items: [SpotlightItem] {
        if finished { return resultItems }
        guard !files.isEmpty else {
            return [SpotlightItem(id: "choose", symbol: "plus.circle", title: "Choose Files…", detail: "or drop them here",
                                  action: { [weak self] in self?.choose() })]
        }
        var items: [SpotlightItem] = []
        if hasMedia {
            for (index, level) in CompressionLevel.allCases.enumerated() {
                items.append(SpotlightItem(id: level.rawValue, symbol: index == 0 ? "dial.medium" : level == .smallest ? "dial.low" : "dial.high",
                                           title: level.title, detail: level.detail, section: index == 0 ? "Make smaller copies" : nil,
                                           action: { [weak self] in self?.compress(level) }))
            }
        }
        let zipDetail = files.count == 1 ? "one .zip, nothing inside changed" : "all \(files.count) in one .zip"
        items.append(SpotlightItem(id: "zip", symbol: "doc.zipper", title: "Zip", detail: zipDetail,
                                   section: hasMedia ? "Or" : nil, action: { [weak self] in self?.zip() }))
        return items
    }

    private var resultItems: [SpotlightItem] {
        var items = results.map { result -> SpotlightItem in
            let output = result.output
            let detail: String
            if output != nil {
                let change = "\(Self.format(result.before)) → \(Self.format(result.after)) · \(result.percentSmaller)% smaller"
                detail = result.note.map { "\(change) · \($0)" } ?? change
            } else {
                detail = result.note ?? "Not changed"
            }
            let name = (output ?? result.source).lastPathComponent
            return SpotlightItem(
                id: result.source.path + (output?.path ?? ""), symbol: output.map(Self.symbol(for:)) ?? "checkmark.circle",
                label: AnyView(ResultLabel(name: name, detail: detail)),
                title: name, detail: detail,
                tint: output == nil ? .secondary : nil, file: output,
                menu: output.map { file in { AnyView(Group {
                    Button("Open") { NSWorkspace.shared.open(file) }
                    Button("Show in Finder") { Dialogs.reveal([file]) }
                }) } },
                action: output.map { file in { Dialogs.reveal([file]) } })
        }
        for failure in failures {
            items.append(SpotlightItem(id: "failed-" + failure.file.path, symbol: "exclamationmark.triangle",
                                       label: AnyView(ResultLabel(name: failure.file.lastPathComponent, detail: failure.message)),
                                       title: failure.file.lastPathComponent, detail: failure.message, tint: .orange))
        }
        let outputs = results.compactMap(\.output)
        if outputs.count > 1 {
            items.append(SpotlightItem(id: "reveal", symbol: "folder", title: "Show All in Finder", separatorAbove: true,
                                       action: { Dialogs.reveal(outputs) }))
        }
        items.append(SpotlightItem(id: "again", symbol: "arrow.counterclockwise", title: "Compress Something Else",
                                   separatorAbove: outputs.count <= 1, action: { [weak self] in self?.reset() }))
        return items
    }

    func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .command("o"):
            choose()
            return true
        case .command("v"):
            paste()
            return true
        case .enter where files.isEmpty && !finished:
            choose()
            return true
        default:
            var selected = selection
            let used = items.handle(key, selection: &selected)
            selection = selected
            return used
        }
    }

    func choose() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose photos, PDFs, videos, sound, or anything to zip."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        set(panel.urls)
    }

    /// Files copied in Finder.
    func paste() {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else {
            return Dialogs.showError(PocketError("Copy files in Finder, then paste them here."))
        }
        set(urls)
    }

    func set(_ urls: [URL]) {
        guard !busy else { return }
        files = urls
        results = []
        failures = []
        selection = 0
        totalSize = 0
        Task {
            let size = await Task.detached(priority: .userInitiated) { urls.reduce(Int64(0)) { $0 + Compressor.size(of: $1) } }.value
            if files == urls { totalSize = size }
        }
    }

    func reset() {
        guard !busy else { return }
        set([])
    }

    func compress(_ level: CompressionLevel) {
        guard !busy, !files.isEmpty else { return }
        busy = true
        progress = 0
        let files = files
        let ffmpeg = Tools.ffmpeg
        job = Task {
            var results: [CompressionResult] = []
            var failures: [(URL, String)] = []
            for (index, file) in files.enumerated() {
                let base = Double(index) / Double(files.count), share = 1 / Double(files.count)
                progress = base
                do {
                    let result = try await Compressor.compress(file, level: level, ffmpeg: ffmpeg) { fraction in
                        Task { @MainActor [weak self] in
                            guard let self, self.busy else { return }
                            self.progress = base + share * fraction
                        }
                    }
                    results.append(result)
                } catch is CancellationError {
                    failures.append((file, "Cancelled; nothing was kept"))
                    break
                } catch {
                    failures.append((file, describe(error)))
                }
                if Task.isCancelled { break }
            }
            finish(results, failures)
        }
    }

    /// Stops the job in progress; what's half-made is removed.
    func cancel() {
        job?.cancel()
        if let zipProcess, zipProcess.isRunning { zipProcess.terminate() }
    }

    func zip() {
        guard !busy, !files.isEmpty else { return }
        busy = true
        progress = nil
        let files = files
        job = Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Compressor.zip(files) { process in
                        Task { @MainActor [weak self] in self?.zipProcess = process }
                    }
                }.value
                finish([result], [])
            } catch is CancellationError {
                finish([], [(files[0], "Cancelled; nothing was kept")])
            } catch {
                finish([], [(files[0], describe(error))])
            }
            zipProcess = nil
        }
    }

    /// For tests and design renders: show a finished job without running one.
    func preview(files: [URL], results: [CompressionResult] = [], failures: [(URL, String)] = []) {
        self.files = files
        finish(results, failures)
    }

    private func finish(_ results: [CompressionResult], _ failures: [(URL, String)]) {
        self.results = results
        self.failures = failures.map { (file: $0.0, message: $0.1) }
        busy = false
        progress = nil
        selection = 0
    }
}

// MARK: - View

/// Compress as Spotlight: what's chosen in the bar, how hard to squeeze as rows, then what each became.
struct CompressView: View {
    @ObservedObject var model: CompressModel

    private var barText: String {
        if model.dropping { return "Drop to compress" }
        if model.finished {
            if model.saved > 0 { return "Saved \(CompressModel.format(model.saved))" }
            return model.results.isEmpty ? "Couldn’t compress" : "Nothing to save"
        }
        guard let first = model.files.first else { return "Choose files to compress" }
        let size = CompressModel.format(model.totalSize)
        return model.files.count == 1 ? "\(first.lastPathComponent) · \(size)" : "\(model.files.count) items · \(size)"
    }

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "arrow.down.right.and.arrow.up.left") {
                Text(barText)
                    .font(.system(size: Spot.barFont))
                    .foregroundStyle(model.files.isEmpty || model.dropping ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { if !model.busy { model.choose() } }
                    .help("Choose files")
            } trailing: {
                if model.busy {
                    // Hover to cancel.
                    SpotlightRing(fraction: model.progress, cancel: model.cancel)
                } else if model.finished {
                    SpotlightDoneMark()
                } else if model.files.isEmpty {
                    SpotlightHint(text: "↩")
                }
            }
            if !model.busy {
                SpotlightList {
                    SpotlightScrollingItems(items: model.items, selection: $model.selection, visibleRows: 7)
                }
                .spotlightTransition(.panel)
            }
        }
        .spotlightMotion(model.busy)
        .spotlightMotion(model.finished)
        .spotlightMotion(model.files)
        .spotlightMotion(model.selection)
        .fileDrop(isTargeted: $model.dropping) { urls in model.set(urls) }
    }
}

/// A result: the file's name gives way (shortened in the middle) so the outcome stays readable.
struct ResultLabel: View {
    var name: String
    var detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name)
                .font(.system(size: Spot.rowFont))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(detail)
                .font(.system(size: Spot.detailFont))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .help("\(name)\n\(detail)")
    }
}

final class CompressPanel: SpotlightPanel {
    let model = CompressModel()

    init() {
        super.init(CompressView(model: model))
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
    }
}

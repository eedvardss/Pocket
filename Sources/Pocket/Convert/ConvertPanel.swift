import Cocoa
import PocketCore
import PocketWeb
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ConvertModel: ObservableObject {
    @Published var file: URL?
    @Published var format = "" {
        didSet { if format != oldValue { selection = 0 } }
    }
    @Published var selection = 0
    @Published private(set) var busy = false
    @Published private(set) var formats: [String]

    private var engine: ConverterEngine?

    /// Formats the native converter writes, shown before the web converter has loaded.
    private static let nativeFormats: Set<String> = {
        let images = ["png", "jpg", "heic", "avif", "tiff", "gif", "bmp", "ico", "pdf"]
        return Set(images).union(NativeConverter.videoExtensions).union(NativeConverter.audioExtensions)
    }()

    init() {
        formats = Self.nativeFormats.sorted()
        if let root = Bundle.main.resourceURL?.appendingPathComponent("converter") {
            let engine = ConverterEngine(root: root)
            engine.formatsLoaded = { [weak self] more in
                self?.formats = Self.nativeFormats.union(more).sorted()
            }
            self.engine = engine
        }
    }

    /// For documents, which only the web converter handles: the usual targets, if it knows them.
    static let documentTargets = ["pdf", "txt", "html", "docx"]

    /// Everything the file can become, most useful first: every format the native converter really
    /// produces from this kind of file (see NativeConverter.targets). Typing filters them: the formats
    /// that start with what's typed, then those that contain it. Only for kinds of file the native
    /// converter doesn't know is something typed offered as it is, as the web converter may know it.
    var suggestions: [String] {
        guard let file, !busy else { return [] }
        let typed = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let source = file.pathExtension.lowercased()
        let native = NativeConverter.targets(forExtension: source)
        let all = native.isEmpty ? formats.filter { $0 != source } : native
        guard !typed.isEmpty else {
            return native.isEmpty ? Self.documentTargets.filter { all.contains($0) } : native
        }
        let starts = all.filter { $0.hasPrefix(typed) }
        let contains = all.filter { !$0.hasPrefix(typed) && $0.contains(typed) }
        let matches = starts + contains
        return matches.isEmpty && native.isEmpty ? [typed] : matches
    }

    /// The rows: formats, with sound-only formats under their own heading after a video's.
    var items: [SpotlightItem] {
        let suggestions = suggestions
        // Only a video offers both video and sound formats.
        let targets = file.map { NativeConverter.targets(forExtension: $0.pathExtension) } ?? []
        let isVideo = targets.contains { NativeConverter.audioExtensions.contains($0) } && targets.contains("mkv")
        // The heading is for the whole list; a filtered one is short enough without it.
        let typing = !format.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let firstAudio = isVideo && !typing ? suggestions.firstIndex { NativeConverter.audioExtensions.contains($0) } : nil
        return suggestions.enumerated().map { index, format in
            SpotlightItem(id: format, symbol: Self.symbol(for: format), title: format.uppercased(),
                          section: index == firstAudio && index > 0 ? "Audio" : nil,
                          action: { [weak self] in self?.convert(to: format) })
        }
    }

    static func symbol(for format: String) -> String {
        if ["png", "jpg", "jpeg", "heic", "avif", "tiff", "gif", "bmp", "ico", "webp", "svg"].contains(format) { return "photo" }
        if NativeConverter.videoExtensions.contains(format) { return "film" }
        if NativeConverter.audioExtensions.contains(format) { return "waveform" }
        return "doc"
    }

    func handle(_ key: SpotlightKey) -> Bool {
        if key == .enter, file == nil {
            choose()
            return true
        }
        if key == .command("o") {
            choose()
            return true
        }
        var selected = selection
        let used = items.handle(key, selection: &selected)
        selection = selected
        return used
    }

    func choose() {
        guard !busy, let picked = Dialogs.pickFile() else { return }
        file = picked
        format = ""
    }

    func convert(to format: String) {
        guard !busy, let file else { return }
        let ext: String
        do {
            ext = try NativeConverter.normalizedExtension(format)
        } catch {
            return Dialogs.showError(error)
        }
        guard let folder = Dialogs.pickFolder() else { return }

        busy = true
        Task {
            defer { busy = false }
            do {
                Dialogs.reveal(try await run(file, ext: ext, folder: folder))
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    /// Native first; the web converter handles everything else.
    private func run(_ file: URL, ext: String, folder: URL) async throws -> [URL] {
        let ffmpeg = Tools.ffmpeg
        var nativeError: Error?
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try NativeConverter.convert(file, to: ext, in: folder, ffmpeg: ffmpeg)
            }.value
            if let result { return [result] }
        } catch {
            nativeError = error
        }

        guard let engine else { throw nativeError ?? PocketError("The converter is missing from Pocket.") }
        do {
            return try await engine.convert(file, to: ext, in: folder)
        } catch {
            // If both failed, the native error is usually the more useful one.
            if let nativeError {
                throw PocketError("\(describe(nativeError))\n\nThe fallback converter also failed: \(describe(error))")
            }
            throw error
        }
    }
}

// MARK: - View

/// Convert as Spotlight: the file and the format you type in the bar, matching formats as rows.
struct ConvertView: View {
    @ObservedObject var model: ConvertModel
    @FocusState private var formatFocused: Bool

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: model.file == nil ? "doc.badge.plus" : "doc", panelBelow: !model.suggestions.isEmpty) {
                if let file = model.file {
                    HStack(spacing: 10) {
                        Text(file.lastPathComponent)
                            .font(.system(size: 19))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                            .onTapGesture(perform: model.choose)
                            .help("Choose another file")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.tertiary)
                        SpotlightField(placeholder: "Format", text: $model.format, focused: $formatFocused)
                    }
                } else {
                    Text("Choose a file to convert")
                        .font(.system(size: Spot.barFont))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: model.choose)
                }
            } trailing: {
                if model.busy {
                    SpotlightRing(fraction: nil)
                } else if model.file == nil {
                    SpotlightHint(text: "↩")
                }
            }
            if !model.suggestions.isEmpty, !model.busy {
                SpotlightList {
                    SpotlightScrollingItems(items: model.items, selection: $model.selection)
                }
                .spotlightTransition(.panel)
            }
        }
        // Typing filters the formats; they slide in and out and the selection glides.
        .spotlightMotion(model.suggestions)
        .spotlightMotion(model.selection)
        .spotlightMotion(model.file)
        .onAppear { formatFocused = true }
        .onChange(of: model.file) { formatFocused = true }
    }
}

final class ConvertPanel: SpotlightPanel {
    let model = ConvertModel()

    init() {
        super.init(ConvertView(model: model), closesWhenInactive: false)
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
    }
}

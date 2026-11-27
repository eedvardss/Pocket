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

    /// What a file can sensibly become, most wanted first, by what kind of file it is.
    static func common(for file: URL) -> [String] {
        let type = UTType(filenameExtension: file.pathExtension.lowercased())
        if type?.conforms(to: .movie) == true || NativeConverter.videoExtensions.contains(file.pathExtension.lowercased()) {
            return ["mp4", "mov", "gif", "mp3"]
        }
        if type?.conforms(to: .audio) == true || NativeConverter.audioExtensions.contains(file.pathExtension.lowercased()) {
            return ["mp3", "m4a", "wav", "flac"]
        }
        if type?.conforms(to: .pdf) == true { return ["png", "jpg", "txt"] }
        if type?.conforms(to: .image) == true { return ["png", "jpg", "heic", "pdf"] }
        if type?.conforms(to: .text) == true || type?.conforms(to: .compositeContent) == true { return ["pdf", "txt", "html", "docx"] }
        return []
    }

    /// The formats a file can turn into at all: a video into video, sound or GIF; sound into sound; an
    /// image into images or PDF. Anything else may become anything the converter knows.
    static func compatible(with file: URL, among formats: [String]) -> [String] {
        let ext = file.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let video = NativeConverter.videoExtensions, audio = NativeConverter.audioExtensions
        let images: Set<String> = ["png", "jpg", "jpeg", "heic", "avif", "tiff", "gif", "bmp", "ico", "webp", "pdf"]
        if type?.conforms(to: .movie) == true || video.contains(ext) {
            return formats.filter { video.contains($0) || audio.contains($0) || $0 == "gif" }
        }
        if type?.conforms(to: .audio) == true || audio.contains(ext) { return formats.filter { audio.contains($0) } }
        if type?.conforms(to: .image) == true { return formats.filter { images.contains($0) } }
        return formats
    }

    /// The formats to offer for what's typed: before typing, what suits the file; then the formats that
    /// start with what's typed, then those that contain it, the ones that suit the file first. Something
    /// typed that matches nothing is still offered, as the converter may know it.
    var suggestions: [String] {
        guard let file, !busy else { return [] }
        let typed = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let source = file.pathExtension.lowercased()
        let available = formats.filter { $0 != source }
        let suited = Self.common(for: file).filter { available.contains($0) && $0 != source }
        guard !typed.isEmpty else { return suited }
        let compatible = Self.compatible(with: file, among: available)
        let ranked = suited + compatible.filter { !suited.contains($0) }
        let starts = ranked.filter { $0.hasPrefix(typed) }
        let contains = ranked.filter { !$0.hasPrefix(typed) && $0.contains(typed) }
        let matches = Array((starts + contains).prefix(5))
        return matches.isEmpty ? [typed] : matches
    }

    static func symbol(for format: String) -> String {
        if ["png", "jpg", "jpeg", "heic", "avif", "tiff", "gif", "bmp", "ico", "webp", "svg"].contains(format) { return "photo" }
        if NativeConverter.videoExtensions.contains(format) { return "film" }
        if NativeConverter.audioExtensions.contains(format) { return "waveform" }
        return "doc"
    }

    func handle(_ key: SpotlightKey) -> Bool {
        let all = suggestions
        switch key {
        case .up, .down:
            guard !all.isEmpty else { return false }
            selection = min(all.count - 1, max(0, selection + (key == .down ? 1 : -1)))
        case .enter:
            if file == nil { choose(); return true }
            guard all.indices.contains(selection) else { return false }
            convert(to: all[selection])
        case .command("o"):
            choose()
        case .command(let character):
            guard let number = Int(character), all.indices.contains(number - 1) else { return false }
            convert(to: all[number - 1])
        case .escape:
            return false
        }
        return true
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
                    ForEach(Array(model.suggestions.enumerated()), id: \.element) { index, format in
                        SpotlightRow(symbol: ConvertModel.symbol(for: format), title: format.uppercased(),
                                     hint: spotlightHint(index, selected: model.selection), selected: index == model.selection,
                                     action: { model.convert(to: format) }, hover: { model.selection = index })
                            .spotlightTransition(.row)
                    }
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

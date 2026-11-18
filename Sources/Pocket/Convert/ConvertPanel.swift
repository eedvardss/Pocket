import Cocoa
import PocketCore
import PocketWeb
import SwiftUI

@MainActor
final class ConvertModel: ObservableObject {
    @Published var file: URL?
    @Published var format = ""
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

    var canConvert: Bool {
        !busy && file != nil && !format.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func choose() {
        guard !busy, let picked = Dialogs.pickFile() else { return }
        file = picked
    }

    func convert() {
        guard canConvert, let file else { return }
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

/// An editable combo box: type any extension or pick from the list.
struct FormatField: NSViewRepresentable {
    @Binding var text: String
    var formats: [String]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSComboBox {
        let field = NSComboBox()
        field.placeholderString = "Output format"
        field.completes = true
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Output format")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSComboBox, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.formats != formats {
            field.removeAllItems()
            field.addItems(withObjectValues: formats)
            context.coordinator.formats = formats
        }
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSComboBoxDelegate {
        var parent: FormatField
        var formats: [String] = []

        init(_ parent: FormatField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSComboBox {
                parent.text = field.stringValue
            }
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            if let field = notification.object as? NSComboBox, let value = field.objectValueOfSelectedItem as? String {
                parent.text = value
            }
        }
    }
}

struct ConvertView: View {
    @ObservedObject var model: ConvertModel

    var body: some View {
        HStack(spacing: 10) {
            Button(action: model.choose) {
                Text(model.file?.lastPathComponent ?? "Choose")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 130)
            }
            .help(model.file?.path ?? "Open file")

            FormatField(text: $model.format, formats: model.formats)
                .frame(width: 160, height: 26)

            if model.busy {
                ProgressView().controlSize(.small).frame(width: 76)
            } else {
                Button("Convert", action: model.convert)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConvert)
            }
        }
        .buttonStyle(.glass)
        .controlSize(.regular)
        .disabled(model.busy)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

final class ConvertPanel: Panel {
    let model = ConvertModel()

    init() {
        super.init(title: "Convert", size: NSSize(width: 420, height: 58), resizable: false)
        setContent(host(ConvertView(model: model)))
    }
}

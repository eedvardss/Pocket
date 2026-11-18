import Cocoa
import PocketCore
import SwiftUI

@MainActor
final class DownloadModel: ObservableObject {
    @Published var link = ""
    @Published var status = ""
    @Published var busy = false

    @Published var kind: DownloadKind {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "downloadKind") }
    }
    @Published var quality: VideoQuality {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "downloadQuality") }
    }
    @Published var folder: URL {
        didSet { UserDefaults.standard.set(folder.path, forKey: "downloadFolder") }
    }

    /// Called after a successful download so the window can close.
    var finished: () -> Void = {}

    init() {
        let defaults = UserDefaults.standard
        kind = defaults.string(forKey: "downloadKind").flatMap(DownloadKind.init) ?? .video
        quality = defaults.string(forKey: "downloadQuality").flatMap(VideoQuality.init) ?? .best
        folder = defaults.string(forKey: "downloadFolder").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    var canSave: Bool {
        !busy && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func chooseFolder() {
        if let picked = Dialogs.pickFolder() { folder = picked }
    }

    func save() {
        guard canSave else { return }
        let url: String
        do {
            url = try DownloadRequest.validatedLink(link)
        } catch {
            status = describe(error)
            return
        }
        let request = DownloadRequest(
            url: url,
            directory: folder.path,
            kind: kind,
            quality: quality,
            ffmpeg: Tools.ffmpeg?.path,
            node: Tools.node?.path
        )
        busy = true
        status = kind == .video ? "Saving video…" : "Saving pictures…"
        Task {
            defer { busy = false }
            do {
                let saved = try await Downloader.run(request)
                Dialogs.reveal([saved])
                link = ""
                status = ""
                finished()
            } catch {
                status = "Couldn’t save"
                Dialogs.showError(error)
            }
        }
    }
}

struct DownloadView: View {
    @ObservedObject var model: DownloadModel
    @FocusState private var linkFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                TextField("Paste link", text: $model.link)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14))
                    .focused($linkFocused)
                    .onSubmit(model.save)
                    .onChange(of: model.link) { model.status = "" }
                    .disabled(model.busy)

                if model.busy {
                    ProgressView().controlSize(.small).frame(width: 64)
                } else {
                    Button("Save", action: model.save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canSave)
                        .frame(width: 64)
                }

                optionsMenu
            }
            Text(model.status)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: 14)
        }
        .buttonStyle(.glass)
        .padding(.horizontal, 14)
        .padding(.top, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { linkFocused = true }
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Save", selection: $model.kind) {
                Text("Video").tag(DownloadKind.video)
                Text("Pictures").tag(DownloadKind.pictures)
            }
            .pickerStyle(.inline)

            Picker("Quality", selection: $model.quality) {
                ForEach(VideoQuality.allCases, id: \.self) { quality in
                    Text(quality.rawValue).tag(quality)
                }
            }
            .pickerStyle(.inline)
            .disabled(model.kind != .video)

            Divider()
            Button("Save to Folder…", action: model.chooseFolder)
                .help(model.folder.path)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .frame(width: 32)
        .help("Options")
        .disabled(model.busy)
    }
}

final class DownloadPanel: Panel {
    let model = DownloadModel()

    init() {
        super.init(title: "Download", size: NSSize(width: 460, height: 90), resizable: false, background: .glass(cornerRadius: 20))
        setContent(host(DownloadView(model: model)))
        model.finished = { [weak self] in self?.close() }
    }
}

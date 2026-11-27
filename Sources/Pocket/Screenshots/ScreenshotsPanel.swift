import Cocoa
import PocketCore
import Quartz
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Window

final class ScreenshotsPanel: Panel, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let library: ScreenshotLibrary
    private var previewURL: URL?

    init(library: ScreenshotLibrary) {
        self.library = library
        super.init(title: "Screenshots", size: NSSize(width: 860, height: 600), resizable: true)
        window?.delegate = self
        window?.hidesOnDeactivate = false
        window?.setFrameAutosaveName("PocketScreenshots")
        window?.contentMinSize = NSSize(width: 560, height: 420)
        setContent(host(ScreenshotsView(library: library, quickLook: { [weak self] url in self?.toggleQuickLook(url) })))
    }

    override func present() {
        super.present()
        library.refresh()
        Task { await library.refreshCounts() }
    }

    // MARK: Quick Look

    func toggleQuickLook(_ url: URL) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, previewURL == url {
            panel.orderOut(nil)
            return
        }
        previewURL = url
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previewURL as NSURL? }
}

// MARK: - Main view

struct ScreenshotsView: View {
    @ObservedObject var library: ScreenshotLibrary
    let quickLook: (URL) -> Void

    @State private var selection: String?
    @State private var layout: Layout
    @State private var showingSettings = false
    @State private var dismissedExisting = false
    @FocusState private var browserFocused: Bool

    enum Layout: String { case grid, list }

    init(library: ScreenshotLibrary, quickLook: @escaping (URL) -> Void, selection: String? = nil, layout: Layout = .grid) {
        self.library = library
        self.quickLook = quickLook
        _selection = State(initialValue: selection)
        _layout = State(initialValue: layout)
    }

    var body: some View {
        VStack(spacing: 0) {
            if library.enabled {
                header
                Divider().opacity(0.6)
                if let banner = banner { banner }
                content
                if let entry = selected {
                    Divider().opacity(0.6)
                    ScreenshotDetail(entry: entry, library: library, quickLook: quickLook)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else {
                ScreenshotsSetup(library: library)
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .background(.background)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search words or what’s in screenshots", text: $library.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                if !library.query.isEmpty {
                    Button { library.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.quaternary.opacity(0.6)))

            Picker("Layout", selection: $layout) {
                Image(systemName: "square.grid.2x2").tag(Layout.grid)
                Image(systemName: "list.bullet").tag(Layout.list)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Grid or list")

            Button {
                library.setPaused(!library.paused)
            } label: {
                Image(systemName: library.paused ? "play.fill" : "pause.fill")
                    .frame(width: 18)
            }
            .help(library.paused ? "Resume reading new screenshots" : "Pause: new screenshots aren’t read or renamed")

            Button { showingSettings.toggle() } label: { Image(systemName: "gearshape") }
                .help("Screenshots settings")
                .popover(isPresented: $showingSettings, arrowEdge: .bottom) { ScreenshotsSettings(library: library) }
        }
        .controlSize(.large)
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .overlay(alignment: .bottomLeading) { status.padding(.leading, 16).offset(y: 18) }
        .padding(.bottom, 16)
    }

    private var status: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(library.paused ? Color.orange : Color.green)
                .frame(width: 6, height: 6)
            Text(statusText)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private var statusText: String {
        let count = library.totalCount == 1 ? "1 screenshot" : "\(library.totalCount) screenshots"
        if let (done, total) = library.indexing { return "\(count) · Reading \(done) of \(total)…" }
        let place = library.folder.lastPathComponent
        var parts: [String] = []
        if library.watchesFolder { parts.append(library.autoRename ? "watching \(place), renaming new ones" : "watching \(place)") }
        if library.nameClipboard {
            parts.append(library.lastClipboardName.map { "last clipboard screenshot: \($0.name)" } ?? "naming clipboard screenshots")
        }
        let joined = parts.joined(separator: ", ")
        let state = library.paused ? "Paused" : joined.isEmpty ? "Not watching" : joined.prefix(1).uppercased() + joined.dropFirst()
        let filtered = library.query.isEmpty ? "" : " · \(library.entries.count) found"
        return "\(count)\(filtered) · \(state)"
    }

    // MARK: Banner

    private var banner: AnyView? {
        if !library.savesToFile, !library.nameClipboard {
            return AnyView(Notice(symbol: "doc.on.clipboard", text: "Your screenshots go to the clipboard. Turn on Name clipboard screenshots in settings to give them names when you paste."))
        }
        if library.unindexedCount > 0, library.indexing == nil, !dismissedExisting {
            let count = library.unindexedCount == 1 ? "1 screenshot" : "\(library.unindexedCount) screenshots"
            return AnyView(Notice(symbol: "photo.stack", text: "\(count) from before are in \(library.folder.lastPathComponent). Read them too? They keep their names.") {
                Button("Not Now") { dismissedExisting = true }
                Button("Read Them") { library.indexExisting() }.buttonStyle(.borderedProminent)
            })
        }
        return nil
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if library.entries.isEmpty {
            EmptyState(searching: !library.query.isEmpty, query: library.query, paused: library.paused, savesToFile: library.savesToFile)
        } else {
            ScrollView {
                Group {
                    switch layout {
                    case .grid:
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 16)], spacing: 18) {
                            ForEach(library.entries) { entry in tile(entry) { ScreenshotTile(entry: entry, selected: selection == entry.id) } }
                        }
                        .padding(16)
                    case .list:
                        LazyVStack(spacing: 2) {
                            ForEach(library.entries) { entry in tile(entry) { ScreenshotRow(entry: entry, selected: selection == entry.id) } }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($browserFocused)
            .onKeyPress(.space) {
                guard let entry = selected else { return .ignored }
                quickLook(entry.url)
                return .handled
            }
            .onKeyPress(.return) {
                guard let entry = selected else { return .ignored }
                NSWorkspace.shared.open(entry.url)
                return .handled
            }
            .onKeyPress(.downArrow) { move(1) }
            .onKeyPress(.rightArrow) { move(1) }
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.leftArrow) { move(-1) }
            .background {
                // Keyboard shortcuts for the selected screenshot, only while the browser has focus.
                Group {
                    Button("") { selected.map(library.copyImage) }.keyboardShortcut("c", modifiers: .command)
                    Button("") { selected.map(library.moveToTrash) }.keyboardShortcut(.delete, modifiers: .command)
                }
                .opacity(0)
                .disabled(!browserFocused || selected == nil)
            }
        }
    }

    private var selected: ScreenshotIndex.Entry? {
        library.entries.first { $0.id == selection }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let entries = library.entries
        guard !entries.isEmpty else { return .ignored }
        let current = entries.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : entries.count)
        selection = entries[min(entries.count - 1, max(0, current + step))].id
        return .handled
    }

    private func tile<Content: View>(_ entry: ScreenshotIndex.Entry, @ViewBuilder _ view: () -> Content) -> some View {
        view()
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { NSWorkspace.shared.open(entry.url) }
            .onTapGesture {
                selection = entry.id
                browserFocused = true
            }
            .onDrag { NSItemProvider(contentsOf: entry.url) ?? NSItemProvider() }
            .contextMenu { menu(entry) }
    }

    @ViewBuilder private func menu(_ entry: ScreenshotIndex.Entry) -> some View {
        Button("Open") { NSWorkspace.shared.open(entry.url) }
        Button("Quick Look") { quickLook(entry.url) }
        Divider()
        Button("Copy Image") { library.copyImage(entry) }
        Button("Copy Text") { library.copyText(entry) }.disabled(entry.text.isEmpty)
        if let suggestion = entry.suggestedName, ScreenshotNaming.isSystemName(entry.fileName, customPrefix: ScreenshotFolder.customPrefix()) {
            Button("Rename to “\(suggestion)”") { library.rename(entry) }
        }
        Button("Show in Finder") { Dialogs.reveal([entry.url]) }
        Divider()
        if ScreenshotReading.imageExtensions.contains(entry.url.pathExtension.lowercased()) {
            Button("Black Out…") { (NSApp.delegate as? AppDelegate)?.openInBlackout(entry.url) }
            Button("Mark Up in Sketch") {
                (NSApp.delegate as? AppDelegate)?.openInSketch(entry.url, name: entry.suggestedName ?? entry.fileName)
            }
            Divider()
        }
        Button("Move to Trash…", role: .destructive) { library.moveToTrash(entry) }
    }
}

// MARK: - Tiles and rows

private extension ScreenshotIndex.Entry {
    /// What to call it: the readable name, whether or not the file has been renamed.
    var title: String {
        if ScreenshotNaming.isSystemName(fileName, customPrefix: ScreenshotFolder.customPrefix()), let suggestedName { return suggestedName }
        return (fileName as NSString).deletingPathExtension
    }

    var isRenamed: Bool { !ScreenshotNaming.isSystemName(fileName, customPrefix: ScreenshotFolder.customPrefix()) }

    var isVideo: Bool { ScreenshotReading.videoExtensions.contains(url.pathExtension.lowercased()) }
}

struct ScreenshotTile: View {
    let entry: ScreenshotIndex.Entry
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Thumbnail(url: entry.url, size: CGSize(width: 260, height: 170))
                .frame(height: 140)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.45)))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 3 : 1)
                }
                .overlay(alignment: .bottomLeading) {
                    if entry.isVideo {
                        Image(systemName: "video.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(5).background(Circle().fill(.black.opacity(0.5))).padding(6)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    if !entry.isRenamed, entry.suggestedName != nil {
                        Image(systemName: "sparkles").font(.system(size: 9))
                            .help("Suggested name. The file keeps its original name: \(entry.fileName)")
                    }
                    Text(entry.captured.formatted(date: .abbreviated, time: .shortened))
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .help(entry.caption)
    }
}

/// The selected screenshot: its name, what it shows, its text and the main actions.
struct ScreenshotDetail: View {
    let entry: ScreenshotIndex.Entry
    @ObservedObject var library: ScreenshotLibrary
    let quickLook: (URL) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Thumbnail(url: entry.url, size: CGSize(width: 160, height: 110))
                .frame(width: 120, height: 78)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.45)))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onTapGesture { quickLook(entry.url) }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .textSelection(.enabled)
                if !entry.caption.isEmpty {
                    Label(entry.caption, systemImage: "eye")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(2)
                        .help("What Apple’s on-device model sees in the screenshot. Searchable.")
                }
                Text(entry.text.isEmpty ? "No text found" : entry.text.split(whereSeparator: \.isNewline).prefix(4).joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text("\(entry.fileName) · \(entry.captured.formatted(date: .abbreviated, time: .shortened))\(sourceNote)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                Button("Quick Look") { quickLook(entry.url) }
                HStack(spacing: 6) {
                    Button("Copy Text") { library.copyText(entry) }.disabled(entry.text.isEmpty)
                    Button("Show in Finder") { Dialogs.reveal([entry.url]) }
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var sourceNote: String {
        switch ScreenshotReading.NameSource(rawValue: entry.nameSource ?? "") {
        case .model: " · named by Apple Intelligence"
        case .text: " · named from its text"
        case .caption: " · named from what it shows"
        case .app: " · named from the app in front"
        case .date: " · no text or picture to name it by"
        case nil: ""
        }
    }
}

struct ScreenshotRow: View {
    let entry: ScreenshotIndex.Entry
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(url: entry.url, size: CGSize(width: 96, height: 64))
                .frame(width: 72, height: 46)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.45)))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(snippet)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(entry.captured.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
    }

    private var snippet: String {
        let text = entry.text.split(whereSeparator: \.isNewline).prefix(3).joined(separator: " · ")
        if !entry.caption.isEmpty { return text.isEmpty ? entry.caption : entry.caption + " — " + text }
        return text.isEmpty ? "No text found" : text
    }
}

struct Thumbnail: View {
    let url: URL
    let size: CGSize
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .transition(.opacity)
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            let loaded = await ThumbnailCache.shared.image(for: url, size: size)
            withAnimation(.easeOut(duration: 0.15)) { image = loaded }
        }
    }
}

// MARK: - Notices and empty states

struct Notice<Actions: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder var actions: Actions

    init(symbol: String, text: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.symbol = symbol
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(.tint)
            Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions.controlSize(.regular)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.09)))
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }
}

struct EmptyState: View {
    let searching: Bool
    let query: String
    let paused: Bool
    var savesToFile = true

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: searching ? "text.magnifyingglass" : "camera.viewfinder")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.tertiary)
            Text(searching ? "Nothing matches “\(query)”" : paused ? "Paused" : savesToFile ? "New screenshots appear here" : "Screenshots saved as files appear here")
                .font(.system(size: 15, weight: .semibold))
            Text(searching ? "Search looks at the words inside each screenshot, what it shows and its name."
                           : paused ? "Resume to read new screenshots." : savesToFile ? "Take one with ⇧⌘4. Pocket reads its text and suggests a name."
                           : "Screenshots you copy with ⌃⇧⌘4 are named on the clipboard instead: paste one into Finder or a chat to see its name.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - First run

struct ScreenshotsSetup: View {
    @ObservedObject var library: ScreenshotLibrary

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("Find screenshots by what’s in them")
                    .font(.system(size: 20, weight: .semibold))
                Text("Pocket reads the text in each new screenshot and suggests a short name, such as xcode-no-such-module-error.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            VStack(alignment: .leading, spacing: 10) {
                point("lock.shield", "Everything happens on this Mac. Nothing is uploaded.")
                point("character.cursor.ibeam", "Files keep their names unless you turn on renaming. Renames can be undone.")
                if library.savesToFile {
                    point("folder", "Watches \(library.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")), where macOS saves screenshots.")
                }
                point("doc.on.clipboard", "Screenshots copied to the clipboard paste as a file with a good name.")
            }
            .frame(maxWidth: 420, alignment: .leading)
            if !library.savesToFile {
                Notice(symbol: "doc.on.clipboard", text: "Your screenshots go to the clipboard. Pocket names them there, so pasting gives a file with a good name. No folder access is needed.")
                    .frame(maxWidth: 520)
            }
            Button("Turn On Screenshots", action: library.enable)
                .buttonStyle(PillButtonStyle(filled: true))
                .keyboardShortcut(.defaultAction)
            Text(library.savesToFile ? "macOS may ask to let Pocket see that folder." : "Nothing is read from your Desktop.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20)
        }
    }
}

// MARK: - Settings

struct ScreenshotsSettings: View {
    @ObservedObject var library: ScreenshotLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Screenshots").font(.headline)

            row("Read new screenshots", "Pause to stop reading and renaming for now.",
                isOn: Binding(get: { !library.paused }, set: { library.setPaused(!$0) }))
            row("Name clipboard screenshots",
                "Screenshots taken to the clipboard (⌃⇧⌘4) paste as a file with a good name, ready a second or two after you take them. Paste sooner and Finder copies are renamed in place; uploads to chats and websites keep the name they were pasted with. The image itself is kept as it is, and Pocket’s copies are deleted after a day.",
                isOn: $library.nameClipboard)
            row("Rename new screenshots",
                "Off: names are only suggested, files keep the names macOS gave them. On: new screenshots are renamed within seconds, never older ones. Every rename can be undone.",
                isOn: $library.autoRename)
            row("Add the date to new names", "xcode-no-such-module-error-2026-11-26.png", isOn: $library.dateInName)
                .disabled(!library.autoRename)
            row("Name with Apple Intelligence", library.modelAvailable
                ? "Uses Apple’s on-device model where it knows the language; otherwise names come from the text."
                : "Not available on this Mac, so names come from the text.", isOn: $library.useModel)
                .disabled(!library.modelAvailable)

            Divider()

            HStack {
                Button("Read Existing (\(library.unindexedCount))", action: library.indexExisting)
                    .disabled(library.unindexedCount == 0 || library.indexing != nil)
                Button("Restore Original Names…", action: library.restoreOriginalNames)
                    .disabled(library.renameCount == 0)
            }
            HStack {
                Button("Rebuild Index", action: library.rebuild).disabled(library.indexing != nil)
                Button("Clear Index…", action: library.clearIndex)
            }
            Text("The index is kept in Pocket’s Application Support folder, readable only by you. It holds the text found in your screenshots and can be cleared or rebuilt at any time.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(18)
        .frame(width: 380)
    }

    private func row(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden()
        }
    }
}

import Cocoa
import PocketCore
import Quartz
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Window

final class ScreenshotsPanel: SpotlightPanel, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let library: ScreenshotLibrary
    private let keys = SpotlightKeyRouter()
    private var previewURL: URL?

    init(library: ScreenshotLibrary) {
        self.library = library
        let keys = keys
        var quickLook: (URL) -> Void = { _ in }
        super.init(ScreenshotsView(library: library, quickLook: { quickLook($0) }, keys: keys))
        quickLook = { [weak self] url in self?.toggleQuickLook(url) }
        onKey = { keys.handler($0) }
        // A finished naming run's list is shown until the window closes (a run still going keeps it).
        onClose = { [weak library] in library?.dismissNamingResults() }
    }

    override func present() {
        super.present()
        library.findUnnamed()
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

/// Screenshots as Spotlight: search in the bar, matching screenshots as rows (↩ opens, ⌘Y Quick Look,
/// drag one out, right-click for the rest). Settings take the panel's place behind the gear.
struct ScreenshotsView: View {
    @ObservedObject var library: ScreenshotLibrary
    let quickLook: (URL) -> Void
    var keys = SpotlightKeyRouter()

    @State private var selection: Int
    @State private var showingSettings: Bool
    /// The folders of unnamed screenshots, to choose which to name.
    @State private var showingUnnamed: Bool
    @FocusState private var searchFocused: Bool
    static let visibleRows = 8

    init(library: ScreenshotLibrary, quickLook: @escaping (URL) -> Void, keys: SpotlightKeyRouter = SpotlightKeyRouter(),
         selection: Int = 0, showingSettings: Bool = false, showingUnnamed: Bool = false) {
        self.library = library
        self.quickLook = quickLook
        self.keys = keys
        _selection = State(initialValue: selection)
        _showingSettings = State(initialValue: showingSettings)
        _showingUnnamed = State(initialValue: showingUnnamed)
    }

    private var currentItems: [SpotlightItem] {
        if library.naming != nil, library.query.isEmpty { return namingItems }
        if showingUnnamed, library.naming == nil, library.unnamedCount > 0 { return unnamedItems }
        if !library.enabled { return setupItems }
        return showingSettings ? settingsItems : resultItems
    }

    var body: some View {
        let items = currentItems
        VStack(spacing: Spot.gap) {
            bar
            SpotlightList {
                SpotlightScrollingItems(items: items, selection: $selection, visibleRows: Self.visibleRows,
                                        focus: library.naming?.current.flatMap { current in items.firstIndex { $0.id == "naming-" + current.path } })
            }
        }
        // Search results and settings slide in and out; the selection glides.
        .spotlightMotion(items.map(\.id))
        .spotlightMotion(selection)
        .spotlightMotion(showingSettings)
        .spotlightMotion(showingUnnamed)
        .spotlightMotion(library.naming == nil)
        .onAppear {
            searchFocused = true
            keys.handler = { handle($0) }
        }
        .onChange(of: library.query) { selection = 0 }
        .onChange(of: showingSettings) { selection = 0 }
        .onChange(of: showingUnnamed) { selection = showingUnnamed ? unnamedItems.count - 1 : 0 }
    }

    private func handle(_ key: SpotlightKey) -> Bool {
        let items = currentItems
        switch key {
        case .escape where showingSettings:
            showingSettings = false
            return true
        case .escape where showingUnnamed:
            showingUnnamed = false
            return true
        case .command(","):
            if library.enabled { showingSettings.toggle() }
            return true
        case .command("y"):
            guard !showingSettings, !showingUnnamed, let entry = entry(at: selection) else { return false }
            quickLook(entry.url)
            return true
        default:
            var selected = selection
            let used = items.handle(key, selection: &selected)
            selection = selected
            return used
        }
    }

    // MARK: Bar

    @ViewBuilder private var bar: some View {
        if library.enabled {
            SpotlightBar(symbol: "magnifyingglass") {
                SpotlightField(placeholder: "Search screenshots", text: $library.query, focused: $searchFocused)
            } trailing: {
                HStack(spacing: 16) {
                    if let naming = library.naming, !naming.finished {
                        // Keeps going with the window closed; hovering the ring offers to stop.
                        Text("\(min(naming.done + 1, naming.total)) of \(naming.total)")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        SpotlightRing(fraction: naming.total > 0 ? Double(naming.done) / Double(naming.total) : nil,
                                      cancel: library.stopNaming)
                    } else if let (done, total) = library.indexing {
                        SpotlightRing(fraction: total > 0 ? Double(done) / Double(total) : nil)
                    }
                    Button { showingSettings.toggle() } label: {
                        Image(systemName: showingSettings ? "gearshape.fill" : "gearshape")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Settings (⌘,)")
                }
            }
        } else {
            SpotlightBar(symbol: "camera.viewfinder") {
                SpotlightBarText(text: "Find screenshots by what’s in them", size: 21)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Rows

    private var setupItems: [SpotlightItem] {
        [SpotlightItem(id: "enable", symbol: "power", title: "Turn On Screenshots", detail: "everything stays on this Mac",
                       action: library.enable)] + unnamedRows
    }

    private func entry(at index: Int) -> ScreenshotIndex.Entry? {
        let items = currentItems
        guard items.indices.contains(index) else { return nil }
        return library.entries.first { $0.id == items[index].id }
    }

    // MARK: Unnamed screenshots elsewhere

    /// The run's files: each with its old name struck through and the new one, the one being named now, or
    /// why it was kept. Choosing a row shows the file in Finder. Stays up as the result until the window closes.
    private var namingItems: [SpotlightItem] {
        guard let run = library.naming else { return [] }
        let results = Dictionary(run.results.map { ($0.original.path, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = run.results.filter { $0.renamed == nil }.count
        var items = run.files.enumerated().map { index, file in
            let result = results[file.path]
            let shown = result?.renamed ?? file
            return SpotlightItem(
                id: "naming-\(file.path)", symbol: "photo",
                icon: AnyView(Thumbnail(url: shown, size: CGSize(width: 96, height: 64))
                    .frame(width: 40, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
                    .opacity(result == nil && run.current != file ? 0.5 : 1)),
                label: AnyView(RenameLabel(original: file, renamed: result?.renamed, note: result?.note,
                                           naming: run.current == file, waiting: result == nil && run.current != file)),
                title: shown.lastPathComponent,
                section: index == 0 && run.finished ? "Renamed \(run.renamed)" + (kept > 0 ? " · \(kept) kept" : "") : nil,
                action: result == nil ? nil : { NSWorkspace.shared.activateFileViewerSelecting([shown]) })
        }
        if run.finished, run.renamed > 0 {
            items.append(SpotlightItem(id: "naming-undo", symbol: "arrow.uturn.backward", title: "Undo",
                                       detail: "put back the original names", separatorAbove: true, action: library.undoNaming))
        }
        return items
    }

    /// One row offering to name the screenshots elsewhere that still have the name they were saved with.
    private var unnamedRows: [SpotlightItem] {
        [unnamedItem, findItem].compactMap { $0 }
    }

    /// Looking further: macOS hides Desktop, Documents and Downloads from Pocket's Spotlight search until
    /// the user allows Pocket in; choosing this lets macOS ask.
    private var findItem: SpotlightItem? {
        guard library.query.isEmpty, library.naming == nil else { return nil }
        if library.lookingForUnnamed {
            return SpotlightItem(id: "find-unnamed", symbol: "magnifyingglass", title: "Finding Unnamed Screenshots", detail: "looking…")
        }
        if library.canLookFurther {
            return SpotlightItem(id: "find-unnamed", symbol: "magnifyingglass", title: "Find Unnamed Screenshots",
                                 detail: "looks in Documents and Downloads", action: library.lookForUnnamed)
        }
        let denied = library.deniedFolders
        guard library.unnamedCount == 0, !denied.isEmpty else { return nil }
        // Once refused, macOS doesn't ask again: the switch is in System Settings.
        return SpotlightItem(id: "find-unnamed", symbol: "magnifyingglass", title: "Find Unnamed Screenshots",
                             detail: "\(denied.joined(separator: ", ")) not allowed", action: {
                                 if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                                     NSWorkspace.shared.open(url)
                                 }
                             })
    }

    private var unnamedItem: SpotlightItem? {
        guard library.query.isEmpty, library.naming == nil, library.unnamedCount > 0 else { return nil }
        let chosen = library.chosenFiles.count
        let folders = library.unnamedFolders.count
        return SpotlightItem(id: "unnamed", symbol: "character.textbox",
                             title: "Name \(chosen > 0 ? chosen : library.unnamedCount) Screenshots",
                             detail: folders == 1 ? "1 folder" : "\(folders) folders",
                             action: { showingUnnamed = true })
    }

    /// Each folder with a check to include it, then the button.
    private var unnamedItems: [SpotlightItem] {
        let names = library.unnamedFolders.map(\.name)
        var items = library.unnamedFolders.enumerated().map { index, folder in
            let denied = library.needsAccess.contains(folder.id)
            // Two folders with the same name show the folder they're in too.
            let title = names.filter { $0 == folder.name }.count > 1
                ? folder.url.deletingLastPathComponent().lastPathComponent + "/" + folder.name : folder.name
            return SpotlightItem(id: "folder-\(folder.id)",
                                 symbol: library.isChosen(folder) ? "checkmark.circle.fill" : "circle",
                                 title: title, detail: denied ? "needs access" : "\(folder.count)",
                                 section: index == 0 ? "Unnamed Screenshots" : nil,
                                 action: denied ? nil : { library.toggle(folder) })
        }
        let chosen = library.chosenFiles.count
        items.append(SpotlightItem(id: "name-run", symbol: "character.textbox",
                                   title: chosen == 1 ? "Name 1 Screenshot" : "Name \(chosen) Screenshots", separatorAbove: true,
                                   action: chosen == 0 ? nil : {
                                       library.nameUnnamed()
                                       showingUnnamed = false
                                   }))
        return items
    }

    private var earlierItem: SpotlightItem? {
        guard library.query.isEmpty, library.unindexedCount > 0, library.indexing == nil else { return nil }
        let count = library.unindexedCount == 1 ? "1 Earlier Screenshot" : "\(library.unindexedCount) Earlier Screenshots"
        return SpotlightItem(id: "earlier", symbol: "photo.stack", title: "Read \(count)",
                             action: library.indexExisting)
    }

    private var resultItems: [SpotlightItem] {
        var items = unnamedRows + (earlierItem.map { [$0] } ?? [])
        items += library.entries.map { entry in
            SpotlightItem(id: entry.id, symbol: "photo",
                          icon: AnyView(Thumbnail(url: entry.url, size: CGSize(width: 96, height: 64))
                              .frame(width: 40, height: 28)
                              .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                              .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
                              .overlay(alignment: .bottomTrailing) {
                                  if entry.isVideo {
                                      Image(systemName: "video.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                                          .padding(2).background(Circle().fill(.black.opacity(0.55)))
                                  }
                              }),
                          title: entry.title, detail: entry.captured.formatted(.dateTime.day().month(.abbreviated).hour().minute()),
                          // A clipboard screenshot is for pasting: ↩ copies it again. A file opens.
                          verb: library.isClipboardScreenshot(entry) ? "Copy" : nil,
                          file: entry.url, menu: { AnyView(menu(entry)) },
                          action: library.isClipboardScreenshot(entry) ? { library.copyImage(entry) } : { NSWorkspace.shared.open(entry.url) })
        }
        if library.entries.isEmpty {
            let searching = !library.query.isEmpty
            items.append(SpotlightItem(
                id: "empty", symbol: searching ? "text.magnifyingglass" : library.paused ? "pause.circle" : "camera.viewfinder",
                title: searching ? "Nothing matches “\(library.query)”" : library.paused ? "Paused"
                    : "Take a screenshot with \(library.savesToFile ? "⇧⌘4" : "⌃⇧⌘4") — it shows up here, named"))
        }
        return items
    }

    private func keepText(_ days: Int) -> String {
        days >= 365 ? "a year" : days == 1 ? "a day" : "\(days) days"
    }

    /// Settings, each a row that ↩ switches.
    private var settingsItems: [SpotlightItem] {
        func onOff(_ on: Bool) -> String { on ? "On" : "Off" }
        var items = [
            SpotlightItem(id: "read", symbol: "text.viewfinder", title: "Read New Screenshots", detail: onOff(!library.paused),
                          section: "Settings", action: { library.setPaused(!library.paused) }),
            SpotlightItem(id: "clipboard", symbol: "doc.on.clipboard", title: "Name Clipboard Screenshots", detail: onOff(library.nameClipboard),
                          action: { library.nameClipboard.toggle() }),
            SpotlightItem(id: "rename", symbol: "character.cursor.ibeam", title: "Rename New Screenshots", detail: onOff(library.autoRename),
                          action: { library.autoRename.toggle() }),
            SpotlightItem(id: "keep", symbol: "clock", title: "Keep Clipboard Screenshots", detail: keepText(library.clipboardKeepDays),
                          action: {
                              let choices = ScreenshotLibrary.keepChoices
                              let next = (choices.firstIndex(of: library.clipboardKeepDays) ?? 0) + 1
                              library.clipboardKeepDays = choices[next % choices.count]
                          }),
        ]
        if library.renameCount > 0 {
            items.append(SpotlightItem(id: "restore", symbol: "arrow.uturn.backward", title: "Restore Original Names",
                                       detail: library.renameCount == 1 ? "1 renamed" : "\(library.renameCount) renamed",
                                       separatorAbove: true, action: library.restoreOriginalNames))
        }
        items.append(SpotlightItem(id: "clear", symbol: "trash", title: "Clear Index", separatorAbove: library.renameCount == 0,
                                   action: library.clearIndex))
        return items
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
            Button("Beautify…") { (NSApp.delegate as? AppDelegate)?.openInBeautify(entry.url) }
            Button("Edit in Photo Editor") { (NSApp.delegate as? AppDelegate)?.openInPhotoEditor(entry.url) }
            Button("Black Out…") { (NSApp.delegate as? AppDelegate)?.openInBlackout(entry.url) }
            Button("Mark Up in Sketch") {
                (NSApp.delegate as? AppDelegate)?.openInSketch(entry.url, name: entry.suggestedName ?? entry.fileName)
            }
            Divider()
        }
        Button("Move to Trash…", role: .destructive) { library.moveToTrash(entry) }
    }
}

// MARK: - Rows

private extension ScreenshotIndex.Entry {
    /// What to call it: the readable name, whether or not the file has been renamed.
    var title: String {
        if ScreenshotNaming.isSystemName(fileName, customPrefix: ScreenshotFolder.customPrefix()), let suggestedName { return suggestedName }
        return (fileName as NSString).deletingPathExtension
    }

    var isRenamed: Bool { !ScreenshotNaming.isSystemName(fileName, customPrefix: ScreenshotFolder.customPrefix()) }

    var isVideo: Bool { ScreenshotReading.videoExtensions.contains(url.pathExtension.lowercased()) }
}

struct Thumbnail: View {
    let url: URL
    let size: CGSize
    @State private var image: NSImage?

    init(url: URL, size: CGSize) {
        self.url = url
        self.size = size
        _image = State(initialValue: ThumbnailCache.shared.cached(for: url, size: size))
    }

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

/// A rename in one line: the old name struck through, an arrow and the new name; while it's being named,
/// "naming…"; when it was kept, the reason. The folder sits small underneath. Long names shorten in the
/// middle and never wrap.
struct RenameLabel: View {
    let original: URL
    let renamed: URL?
    let note: String?
    let naming: Bool
    let waiting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let renamed {
                    name(original).font(.system(size: 13)).strikethrough().foregroundStyle(.tertiary)
                    arrow
                    name(renamed).font(.system(size: Spot.rowFont)).foregroundStyle(.primary).layoutPriority(1)
                } else if naming {
                    name(original).font(.system(size: Spot.rowFont)).foregroundStyle(.primary)
                    arrow
                    Text("naming…").font(.system(size: 13)).foregroundStyle(.tertiary).fixedSize()
                } else {
                    name(original).font(.system(size: Spot.rowFont)).foregroundStyle(waiting ? .tertiary : .secondary)
                    if let note {
                        Text(note).font(.system(size: 13)).foregroundStyle(.tertiary).fixedSize()
                    }
                }
            }
            Text(Self.folder(original))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
    }

    private func name(_ url: URL) -> Text {
        Text(url.deletingPathExtension().lastPathComponent)
    }

    /// The folder it's in and the one above, enough to recognise it ("Pictures/Old phone").
    static func folder(_ url: URL) -> String {
        url.deletingLastPathComponent().pathComponents.suffix(2).joined(separator: "/")
    }
}

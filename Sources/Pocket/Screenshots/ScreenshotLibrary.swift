import Cocoa
import os
import PocketCore
import QuickLookThumbnailing
import SwiftUI

/// The app's side of Screenshots: settings, the background service, and what the window shows.
@MainActor
final class ScreenshotLibrary: ObservableObject {
    enum Keys {
        static let enabled = "screenshotsEnabled"
        static let paused = "screenshotsPaused"
        static let autoRename = "screenshotsAutoRename"
        static let dateInName = "screenshotsDateInName"
        static let useModel = "screenshotsUseModel"
        static let clipboard = "screenshotsClipboard"
        /// How many days named clipboard screenshots are kept.
        static let clipboardKeepDays = "screenshotsClipboardKeepDays"
        static let since = "screenshotsSince"
        /// A different folder to watch instead of the system one (for testing: `-screenshotsFolder /path`).
        static let folderOverride = "screenshotsFolder"
        /// Where the index and rename log live, instead of Application Support (for testing).
        static let dataOverride = "screenshotsDataFolder"
    }

    @Published private(set) var enabled: Bool
    @Published private(set) var paused: Bool
    @Published var autoRename: Bool { didSet { save(Keys.autoRename, autoRename) } }
    @Published var dateInName: Bool { didSet { save(Keys.dateInName, dateInName) } }
    @Published var useModel: Bool { didSet { save(Keys.useModel, useModel) } }
    /// Name screenshots taken to the clipboard (on by default once Screenshots is on).
    @Published var nameClipboard: Bool { didSet { defaults.set(nameClipboard, forKey: Keys.clipboard); updateClipboardNamer() } }
    /// How long named clipboard screenshots stay in the list (the newest 500 at most).
    @Published var clipboardKeepDays: Int { didSet { defaults.set(clipboardKeepDays, forKey: Keys.clipboardKeepDays) } }
    static let keepChoices = [7, 30, 365]
    /// Where Pocket keeps the clipboard screenshots it named.
    let clipboardFolder: URL
    /// The last clipboard screenshot Pocket named, for the window.
    @Published private(set) var lastClipboardName: ClipboardScreenshotNamer.Result?
    /// Called when a clipboard screenshot was named (the menu bar icon gives a short sign).
    var onClipboardNamed: ((ClipboardScreenshotNamer.Result) -> Void)?
    private var clipboardNamer: ClipboardScreenshotNamer?
    @Published private(set) var folder: URL
    @Published private(set) var entries: [ScreenshotIndex.Entry] = []
    @Published private(set) var totalCount = 0
    @Published var query = "" { didSet { scheduleSearch() } }
    /// (done, total) while reading existing screenshots.
    @Published private(set) var indexing: (Int, Int)?
    @Published private(set) var unindexedCount = 0
    @Published private(set) var renameCount = 0
    @Published private(set) var errorMessage: String?
    /// Screenshots elsewhere in the home folder that still have the name they were saved with, by folder.
    @Published private(set) var unnamedFolders: [UnnamedScreenshots.Folder] = []
    /// Folders chosen or left out by hand (otherwise each folder's default applies).
    @Published private(set) var folderChoices: [String: Bool] = [:]
    /// While naming them: how far it got.
    @Published private(set) var naming: UnnamedScreenshots.Progress?
    /// Folders macOS didn't let Pocket into.
    @Published private(set) var needsAccess: Set<String> = []
    /// Whether macOS lets Pocket into Desktop, Documents and Downloads, as found when the user chose to look.
    @Published private(set) var folderAccess: [String: UnnamedScreenshots.FolderAccess]
    /// Looking through the folders on disk (after choosing Find Unnamed Screenshots).
    @Published private(set) var lookingForUnnamed = false
    private var spotlightUnnamed: [URL] = []
    private var diskUnnamed: [URL] = []
    private var unnamedFinder: UnnamedScreenshotFinder?
    private var namingTask: Task<Void, Never>?
    private static let accessKey = "unnamedFolderAccess"
    /// What the last walk of the disk found (Spotlight doesn't show Pocket the protected folders).
    private static let walkKey = "unnamedWalk"
    private let logger = Logger(subsystem: "lv.edvards.Pocket", category: "unnamed")

    private(set) var service: ScreenshotService?
    private var folderTimer: Timer?
    private var searchTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private let defaults: UserDefaults
    private let indexURL: URL
    private let log: RenameLog

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.string(forKey: Keys.dataOverride), !data.isEmpty {
            let folder = URL(fileURLWithPath: (data as NSString).expandingTildeInPath, isDirectory: true)
            indexURL = folder.appendingPathComponent("index.sqlite")
            log = RenameLog(url: folder.appendingPathComponent("renames.jsonl"))
        } else {
            indexURL = ScreenshotIndex.defaultURL
            log = RenameLog()
        }
        enabled = defaults.bool(forKey: Keys.enabled)
        paused = defaults.bool(forKey: Keys.paused)
        autoRename = defaults.bool(forKey: Keys.autoRename)
        dateInName = defaults.bool(forKey: Keys.dateInName)
        useModel = defaults.object(forKey: Keys.useModel) as? Bool ?? true
        nameClipboard = defaults.object(forKey: Keys.clipboard) as? Bool ?? true
        clipboardKeepDays = defaults.object(forKey: Keys.clipboardKeepDays) as? Int ?? 30
        if let data = defaults.string(forKey: Keys.dataOverride), !data.isEmpty {
            clipboardFolder = URL(fileURLWithPath: (data as NSString).expandingTildeInPath, isDirectory: true).appendingPathComponent("Clipboard")
        } else {
            clipboardFolder = ClipboardScreenshots.defaultFolder
        }
        folder = Self.watchedFolder(defaults)
        let stored = defaults.dictionary(forKey: Self.accessKey) as? [String: String] ?? [:]
        folderAccess = stored.compactMapValues(UnnamedScreenshots.FolderAccess.init)
        let access = UnnamedScreenshots.protectedFolders.map { "\($0)=\(folderAccess[$0]?.rawValue ?? "unknown")" }.joined(separator: " ")
        logger.notice("launch: screenshots \(self.enabled ? "on" : "off", privacy: .public), folder access \(access, privacy: .public)")
    }

    static func watchedFolder(_ defaults: UserDefaults) -> URL {
        if let path = defaults.string(forKey: Keys.folderOverride), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return ScreenshotFolder.current()
    }

    private func save(_ key: String, _ value: Bool) {
        defaults.set(value, forKey: key)
        pushSettings()
    }

    private var settings: ScreenshotService.Settings {
        ScreenshotService.Settings(autoRename: autoRename, dateInName: dateInName, useModel: useModel)
    }

    private func pushSettings() {
        let settings = settings
        Task { await service?.update(settings) }
    }

    // MARK: Clipboard screenshots in the list

    func isClipboardScreenshot(_ entry: ScreenshotIndex.Entry) -> Bool {
        entry.path.hasPrefix(clipboardFolder.path + "/")
    }

    /// Indexes a clipboard screenshot Pocket just named: its name, text, description and size.
    func addClipboardScreenshot(_ result: ClipboardScreenshotNamer.Result) {
        guard let index = service?.index, let id = ScreenshotFolder.identity(result.file) else { return }
        let size = ScreenshotReading.pixelSize(at: result.file) ?? .zero
        let entry = ScreenshotIndex.Entry(id: id, path: result.file.path, originalName: result.file.lastPathComponent,
                                          suggestedName: result.name, nameSource: result.source.rawValue, captured: result.captured,
                                          text: result.text, caption: result.caption, width: Int(size.width), height: Int(size.height))
        try? index.upsert(entry)
        changed()
    }

    /// On start: brings over the ones earlier versions kept in Caches, reads any not yet in the list, and
    /// forgets the ones cleaned up since.
    private func adoptClipboardScreenshots(_ service: ScreenshotService) async {
        let folder = clipboardFolder
        if folder == ClipboardScreenshots.defaultFolder { ClipboardScreenshots.migrate(to: folder) }
        let index = service.index
        let known = Set(index.allEntries().map(\.id))
        for entry in index.allEntries() where isClipboardScreenshot(entry) && !FileManager.default.fileExists(atPath: entry.path) {
            try? index.remove(id: entry.id)
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension.lowercased() == "png" && !UnnamedScreenshots.isUnnamed(file.lastPathComponent) {
            guard let id = ScreenshotFolder.identity(file), !known.contains(id) else { continue }
            await service.process(file, allowRename: false)
        }
        changed()
    }

    #if DEBUG
    /// Adds a clipboard screenshot as if Pocket had just named it (tests).
    func addClipboardScreenshotForTesting(_ result: ClipboardScreenshotNamer.Result) {
        addClipboardScreenshot(result)
    }
    #endif

    // MARK: Unnamed screenshots elsewhere

    /// Starts looking (Spotlight's metadata only, kept up to date) the first time the window opens.
    func findUnnamed() {
        guard unnamedFinder == nil else { return }
        diskUnnamed = (defaults.stringArray(forKey: Self.walkKey) ?? []).map { URL(fileURLWithPath: $0) }
        walked = defaults.object(forKey: Self.walkKey) != nil
        let finder = UnnamedScreenshotFinder()
        finder.changed = { [weak self] files in
            self?.spotlightUnnamed = files
            self?.updateUnnamed()
        }
        unnamedFinder = finder
        finder.start()
    }

    private func updateUnnamed() {
        // Spotlight's live list, plus what a walk of the disk found where Spotlight couldn't look.
        var seen = Set<String>()
        let files = (spotlightUnnamed + diskUnnamed).filter { seen.insert($0.standardizedFileURL.path).inserted && FileManager.default.fileExists(atPath: $0.path) }
        unnamedFolders = UnnamedScreenshots.folders(files)
        logger.notice("unnamed: \(files.count, privacy: .public) in \(self.unnamedFolders.count, privacy: .public) folders")
    }

    /// Some protected folder hasn't been looked in yet (macOS hides them from Spotlight for Pocket until
    /// the user allows it).
    var canLookFurther: Bool {
        // Also until a walk of the disk has finished once: Spotlight alone never shows Pocket those folders.
        !walked || UnnamedScreenshots.protectedFolders.contains { (folderAccess[$0] ?? .unknown) == .unknown }
    }

    /// A walk of the disk has finished at least once.
    @Published private(set) var walked = false

    var deniedFolders: [String] {
        UnnamedScreenshots.protectedFolders.filter { folderAccess[$0] == .denied }
    }

    /// Looks in Desktop, Documents and Downloads (macOS asks once whether Pocket may), then walks the
    /// folders it may see, reading names only, and asks Spotlight again.
    func lookForUnnamed() {
        guard !lookingForUnnamed else { return }
        lookingForUnnamed = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task.detached(priority: .utility) { [weak self] in
            let access = UnnamedScreenshots.requestAccess(home: home)
            let found = UnnamedScreenshots.scanAllowed(home: home, access: access)
            await self?.finishLooking(access: access, found: found)
        }
    }

    private func finishLooking(access: [String: UnnamedScreenshots.FolderAccess], found: [URL]) {
        folderAccess = access
        defaults.set(access.mapValues(\.rawValue), forKey: Self.accessKey)
        diskUnnamed = found
        defaults.set(found.map(\.path), forKey: Self.walkKey)
        walked = true
        lookingForUnnamed = false
        updateUnnamed()
        unnamedFinder?.restart()
    }

    func isChosen(_ folder: UnnamedScreenshots.Folder) -> Bool {
        !needsAccess.contains(folder.id) && (folderChoices[folder.id] ?? folder.checkedByDefault)
    }

    func toggle(_ folder: UnnamedScreenshots.Folder) {
        folderChoices[folder.id] = !isChosen(folder)
    }

    var unnamedCount: Int { unnamedFolders.reduce(0) { $0 + $1.count } }
    var chosenFiles: [URL] { unnamedFolders.filter(isChosen).flatMap(\.files) }

    /// Names the chosen screenshots in place, one at a time in the background, logging each rename so
    /// Restore Original Names undoes them. Keeps going when the window closes.
    func nameUnnamed() {
        let files = chosenFiles
        guard namingTask == nil, !files.isEmpty else { return }
        let log = log, useModel = useModel, dateInName = dateInName
        naming = UnnamedScreenshots.Progress(total: files.count)
        let box = WeakLibrary(self)
        namingTask = Task.detached(priority: .background) {
            let result = await UnnamedScreenshots.name(files, log: log, namer: { url, lines, captured in
                let image = useModel ? (try? ScreenshotReading.cgImage(at: url)) ?? nil : nil
                return await ScreenshotReading.name(for: lines, image: image, captured: captured, useModel: useModel)
            }, dateSuffix: { dateInName ? ScreenshotNaming.dateSuffix($0) : nil }, progress: { progress in
                Task { @MainActor in box.library?.naming = progress }
            })
            await MainActor.run { box.library?.finishNaming(result) }
        }
    }

    private func finishNaming(_ result: UnnamedScreenshots.Progress) {
        logger.notice("named \(result.renamed, privacy: .public) of \(result.total, privacy: .public), \(result.needsAccess.count, privacy: .public) folders need access")
        needsAccess.formUnion(result.needsAccess)
        // The list of what was renamed stays up as the result until the window closes.
        var finished = result
        finished.finished = true
        naming = finished
        namingTask = nil
        renameCount = log.records().count
    }

    /// Clears a finished run's list (when the window closes). A run still going keeps its list.
    func dismissNamingResults() {
        guard naming?.finished == true else { return }
        naming = nil
    }

    /// Puts the last run's names back and clears its list.
    func undoNaming() {
        guard let run = naming, run.finished else { return }
        let renames = run.renames, log = log
        naming = nil
        Task.detached(priority: .userInitiated) { [box = WeakLibrary(self)] in
            let undone = UnnamedScreenshots.undo(renames, log: log)
            await MainActor.run {
                box.library?.logger.notice("put back \(undone, privacy: .public) of \(renames.count, privacy: .public) names")
                box.library?.renameCount = log.records().count
            }
        }
    }

    func stopNaming() {
        namingTask?.cancel()
    }

    #if DEBUG
    /// Shows unnamed screenshots and naming progress without looking or naming (tests and design renders).
    func previewUnnamed(_ folders: [UnnamedScreenshots.Folder], naming: UnnamedScreenshots.Progress? = nil, needsAccess: Set<String> = [],
                        access: [String: UnnamedScreenshots.FolderAccess]? = nil, looking: Bool = false) {
        if let access {
            folderAccess = access
            walked = !access.isEmpty
        }
        lookingForUnnamed = looking
        unnamedFolders = folders
        self.naming = naming
        self.needsAccess = needsAccess
    }
    #endif

    // MARK: Starting and stopping

    func startIfEnabled() {
        if enabled { start() }
    }

    /// Turns Screenshots on: from now on new screenshots in the folder are read and named.
    func enable() {
        defaults.set(true, forKey: Keys.enabled)
        if defaults.object(forKey: Keys.since) == nil { defaults.set(Date(), forKey: Keys.since) }
        enabled = true
        start()
    }

    private func start() {
        guard service == nil else { return }
        do {
            let index = try ScreenshotIndex(url: indexURL)
            let since = defaults.object(forKey: Keys.since) as? Date ?? Date()
            let service = ScreenshotService(index: index, log: log, folder: folder, settings: settings, since: since)
            self.service = service
            Task {
                await service.setOnChange { [weak self] in
                    Task { @MainActor in self?.changed() }
                }
                await service.setPaused(paused)
                await self.adoptClipboardScreenshots(service)
                // Screenshots that go to the clipboard need no folder, so the Desktop isn't touched.
                if !paused, watchesFolder { await service.start() }
                await refreshCounts()
            }
            refresh()
        } catch {
            errorMessage = describe(error)
        }
        updateClipboardNamer()
        // Follow the user moving the screenshot folder (Screenshot app › Options › Save to).
        folderTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFolder() }
        }
    }

    private var wasWatchingFolder: Bool?

    private func checkFolder() {
        // Follow switching between saving screenshots to a folder and to the clipboard.
        let watching = watchesFolder
        if wasWatchingFolder != nil, wasWatchingFolder != watching, !paused {
            Task { if watching { await service?.start() } else { await service?.stopWatching() } }
        }
        wasWatchingFolder = watching
        let current = Self.watchedFolder(defaults)
        guard current.standardizedFileURL.path != folder.standardizedFileURL.path else { return }
        folder = current
        Task {
            await service?.setFolder(current)
            await refreshCounts()
        }
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        defaults.set(paused, forKey: Keys.paused)
        Task {
            await service?.setPaused(paused)
            if paused {
                await service?.stopWatching()
                indexTask?.cancel()
            } else if watchesFolder {
                await service?.start()
            }
        }
        updateClipboardNamer()
    }

    /// Whether a folder is watched: only when macOS saves screenshots as files.
    var watchesFolder: Bool { savesToFile }

    private func updateClipboardNamer() {
        guard enabled, nameClipboard, !paused else {
            clipboardNamer?.stop()
            return
        }
        if clipboardNamer == nil {
            let namer = ClipboardScreenshotNamer(folder: clipboardFolder, useModel: { [weak self] in self?.useModel ?? true },
                                                 retention: { [weak self] in TimeInterval((self?.clipboardKeepDays ?? 30) * 24 * 3600) })
            namer.onNamed = { [weak self] result in
                // Every one goes in the list, named and searchable.
                self?.addClipboardScreenshot(result)
                guard result.rewritten else { return }
                self?.lastClipboardName = result
                self?.onClipboardNamed?(result)
            }
            clipboardNamer = namer
        }
        clipboardNamer?.start()
    }

    // MARK: What the window shows

    private var changeScheduled = false

    /// Called by the service whenever the index changes; coalesced so bursts refresh once.
    private func changed() {
        guard !changeScheduled else { return }
        changeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            changeScheduled = false
            refresh()
            // A screenshot read by the folder watcher is no longer one "from before": without this the
            // count could stay stale when the watcher finished a file after Read Existing had counted.
            Task { await self.refreshCounts() }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    func refresh() {
        guard let index = service?.index else { return }
        let query = query
        let log = log
        Task.detached(priority: .userInitiated) {
            let found = index.search(query)
            let total = index.count
            let renames = log.records().count
            await MainActor.run {
                self.entries = found
                self.totalCount = total
                self.renameCount = renames
            }
        }
    }

    func refreshCounts() async {
        guard let service else { return }
        guard watchesFolder else {
            unindexedCount = 0
            renameCount = log.records().count
            return
        }
        let count = await service.unindexedCount()
        unindexedCount = count
        renameCount = log.records().count
    }

    // MARK: Actions

    func indexExisting() {
        guard let service, indexTask == nil else { return }
        indexing = (0, unindexedCount)
        indexTask = Task {
            await service.indexExisting { done, total in
                Task { @MainActor in self.indexing = (done, total) }
            }
            indexing = nil
            indexTask = nil
            await refreshCounts()
            refresh()
        }
    }

    func rebuild() {
        guard let service, indexTask == nil else { return }
        indexing = (0, 0)
        indexTask = Task {
            await service.rebuild { done, total in
                Task { @MainActor in self.indexing = (done, total) }
            }
            indexing = nil
            indexTask = nil
            await refreshCounts()
            refresh()
        }
    }

    func clearIndex() {
        guard confirm("Clear the screenshot index?",
                      "Pocket forgets the text it read from your screenshots. The screenshots themselves stay where they are.",
                      button: "Clear") else { return }
        Task {
            await service?.clearIndex()
            await refreshCounts()
        }
    }

    func restoreOriginalNames() {
        let count = log.records().count
        guard count > 0, confirm("Restore \(count == 1 ? "1 original name" : "\(count) original names")?",
                                 "Screenshots Pocket renamed get the names macOS gave them back.", button: "Restore") else { return }
        Task {
            guard let result = await service?.restoreOriginalNames() else { return }
            if result.skipped > 0 {
                let alert = NSAlert()
                alert.messageText = "Restored \(result.restored.count), skipped \(result.skipped)"
                alert.informativeText = "Skipped screenshots were moved, deleted, or their old name is taken again. They stay on the list, so you can try again later."
                alert.runModal()
            }
            await refreshCounts()
        }
    }

    func rename(_ entry: ScreenshotIndex.Entry) {
        Task {
            do {
                _ = try await service?.renameToSuggestion(id: entry.id)
            } catch {
                Dialogs.showError(error)
            }
        }
    }

    func moveToTrash(_ entry: ScreenshotIndex.Entry) {
        guard confirm("Move “\(entry.fileName)” to the Trash?", "You can put it back from the Trash.", button: "Move to Trash") else { return }
        NSWorkspace.shared.recycle([entry.url]) { _, error in
            Task { @MainActor in
                if let error { Dialogs.showError(error) } else { await self.service?.forget(id: entry.id) }
            }
        }
    }

    func copyImage(_ entry: ScreenshotIndex.Entry) {
        let board = NSPasteboard.general
        board.clearContents()
        if let image = NSImage(contentsOf: entry.url) {
            board.writeObjects([image, entry.url as NSURL])
        } else {
            board.writeObjects([entry.url as NSURL])
        }
    }

    func copyText(_ entry: ScreenshotIndex.Entry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
    }

    private func confirm(_ title: String, _ detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Whether macOS currently saves screenshots as files (it can put them on the clipboard instead).
    var savesToFile: Bool { defaults.string(forKey: Keys.folderOverride) != nil || ScreenshotFolder.savesToFile() }

    var modelAvailable: Bool { ScreenshotReading.modelCanName(language: "en") }
}

/// Small thumbnails, made by Quick Look and kept in memory.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private func key(_ url: URL, _ size: CGSize) -> NSString {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(modified)|\(Int(size.width))" as NSString
    }

    /// An already-made thumbnail, without waiting.
    func cached(for url: URL, size: CGSize) -> NSImage? { cache.object(forKey: key(url, size)) }

    func image(for url: URL, size: CGSize) async -> NSImage? {
        let key = key(url, size)
        if let cached = cache.object(forKey: key) { return cached }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = thumbnail.nsImage
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Lets a background task reach the library without keeping it alive.
private final class WeakLibrary: @unchecked Sendable {
    weak var library: ScreenshotLibrary?
    init(_ library: ScreenshotLibrary) { self.library = library }
}

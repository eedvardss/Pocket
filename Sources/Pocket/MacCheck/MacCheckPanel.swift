import Cocoa
import PocketCore
import SwiftUI

@MainActor
final class MacCheckModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case sampling
        case done
        case failed(String)
    }

    enum SpaceState: Equatable {
        case idle
        case measuring([MacCheck.SpaceItem], total: Int)
        case done([MacCheck.SpaceItem])
    }

    @Published private(set) var phase: Phase = .idle
    /// 0…1 while sampling.
    @Published private(set) var progress: Double = 0
    @Published private(set) var snapshot: MacCheck.Snapshot?
    @Published private(set) var verdict: MacCheck.Verdict?
    @Published private(set) var startupItems: [MacCheck.StartupItem] = []
    @Published private(set) var space: SpaceState = .idle
    /// The selected row; nil selects Check Again, so ↩ checks again rather than quitting an app.
    @Published var selection: Int?

    /// How long to watch. Long enough to see sustained work, short enough to wait for.
    let sampleSeconds: Double
    private let sampler: @Sendable () throws -> [MacCheck.ProcessSample]
    private var task: Task<Void, Never>?
    private var spaceTask: Task<Void, Never>?

    init(sampleSeconds: Double = 5, sampler: @escaping @Sendable () throws -> [MacCheck.ProcessSample] = { try MacCheck.sampleProcesses() }) {
        self.sampleSeconds = sampleSeconds
        self.sampler = sampler
    }

    var isSampling: Bool { phase == .sampling }

    var isMeasuringSpace: Bool {
        if case .measuring = space { return true }
        return false
    }

    func start() {
        guard phase != .sampling else { return }
        selection = nil
        phase = .sampling
        progress = 0
        let seconds = sampleSeconds
        let sampler = sampler
        task = Task {
            do {
                let first = try await Task.detached { try sampler() }.value
                let started = Date()
                let steps = max(1, Int(seconds * 20))
                for step in 1...steps {
                    try await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                    withAnimation(.linear(duration: seconds / Double(steps))) { progress = Double(step) / Double(steps) }
                }
                let second = try await Task.detached { try sampler() }.value
                let elapsed = Date().timeIntervalSince(started)
                let reading = await Task.detached { () -> (MacCheck.Memory, MacCheck.Battery?, MacCheck.Disk?, [MacCheck.StartupItem]) in
                    (MacCheck.readMemory(), MacCheck.readBattery(), MacCheck.readDisk(), MacCheck.readStartupItems())
                }.value
                let culprits = MacCheck.culprits(before: first, after: second, seconds: elapsed,
                                                 excluding: [ProcessInfo.processInfo.processIdentifier])
                let snapshot = MacCheck.Snapshot(culprits: culprits, thermal: MacCheck.Thermal(ProcessInfo.processInfo.thermalState),
                                                 memory: reading.0, battery: reading.1, disk: reading.2,
                                                 coreCount: ProcessInfo.processInfo.activeProcessorCount)
                show(snapshot, startup: reading.3)
            } catch is CancellationError {
                phase = snapshot == nil ? .idle : .done
            } catch {
                phase = .failed(describe(error))
            }
        }
    }

    func cancel() {
        task?.cancel()
        spaceTask?.cancel()
    }

    private func show(_ snapshot: MacCheck.Snapshot, startup: [MacCheck.StartupItem]) {
        withAnimation(.smooth(duration: 0.45)) {
            self.snapshot = snapshot
            verdict = MacCheck.verdict(for: snapshot)
            startupItems = startup
            phase = .done
        }
    }

    #if DEBUG
    /// Culprits shown as quittable in previews, whether or not they're running here.
    var previewQuittable: Set<String>?

    /// Shows a finished check without sampling (tests and previews).
    func preview(_ snapshot: MacCheck.Snapshot, startup: [MacCheck.StartupItem] = [], space: SpaceState = .idle) {
        self.snapshot = snapshot
        verdict = MacCheck.verdict(for: snapshot)
        startupItems = startup
        self.space = space
        phase = .done
    }

    func previewSampling(progress: Double) {
        phase = .sampling
        self.progress = progress
    }
    #endif

    // MARK: Find big stuff

    /// Off for screen recordings, so personal folder names don't show.
    var includeHomeFolders = true
    /// Stop waiting after this long even if a folder is still being read.
    var spaceTimeLimit: TimeInterval = 8

    func findBigStuff() {
        if case .measuring = space { return }
        let locations = MacCheck.spaceLocations(includeHomeFolders: includeHomeFolders)
        let limit = spaceTimeLimit
        space = .measuring([], total: locations.count)
        let measuring = Task {
            await MacCheck.measure(locations, timeLimit: limit) { item in
                Task { @MainActor in
                    if case .measuring(var found, let total) = self.space {
                        found.append(item)
                        self.space = .measuring(found.sorted { $0.bytes > $1.bytes }, total: total)
                    }
                }
            }
        }
        spaceTask = Task {
            // A folder can block while macOS decides whether to allow it; don't wait for it forever.
            let finished = await withTaskGroup(of: [MacCheck.SpaceItem]?.self) { group in
                group.addTask { await measuring.value }
                group.addTask {
                    try? await Task.sleep(for: .seconds(limit + 4))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard !Task.isCancelled else { return }
            var items = finished ?? []
            if finished == nil, case .measuring(let found, _) = space { items = found }
            withAnimation(.smooth(duration: 0.3)) { space = .done(items) }
        }
    }

    // MARK: Quitting

    /// The running app behind a culprit, if it's an ordinary app that can be asked to quit.
    func runningApp(for culprit: MacCheck.Culprit, among apps: [NSRunningApplication] = NSWorkspace.shared.runningApplications) -> NSRunningApplication? {
        guard culprit.kind == .app, let bundle = culprit.bundlePath else { return nil }
        let protected: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver"]
        return apps.first { app in
            app.activationPolicy == .regular
                && app.bundleURL?.path == bundle
                && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
                && !protected.contains(app.bundleIdentifier ?? "")
        }
    }

    /// Asks the app to quit, like choosing Quit from its menu (it can still ask to save).
    func quit(_ culprit: MacCheck.Culprit) {
        guard let app = runningApp(for: culprit) else { return }
        let alert = NSAlert()
        alert.messageText = "Quit \(culprit.name)?"
        alert.informativeText = "\(culprit.name) will close as if you chose Quit in its menu, so it can still ask to save your work."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        if let icon = app.icon { alert.icon = icon }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        app.terminate()
        // Check again once it has had a moment to close.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.start() }
    }
}

// MARK: - Formatting

enum CheckFormat {
    /// Sizes on disk, counted as Finder does.
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// Memory, counted as Activity Monitor does (so 48 GB of RAM reads "48 GB").
    static func memory(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }

    static func cores(_ cores: Double) -> String {
        if cores < 0.05 { return "idle" }
        let number = cores.formatted(.number.precision(.fractionLength(cores < 10 ? 1 : 0)))
        return number + (cores >= 0.95 && cores < 1.05 ? " core" : " cores")
    }

    static func minutes(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

// MARK: - Rows

extension MacCheckModel {
    /// The panel's rows for the finished check: the busiest programs (quit the ordinary apps), then what
    /// you can do next. Big stuff appears under Find Big Stuff once asked for.
    var items: [SpotlightItem] {
        guard phase == .done, let snapshot else {
            if case .failed(let message) = phase {
                return [SpotlightItem(id: "error", symbol: "exclamationmark.triangle", title: message),
                        SpotlightItem(id: "again", symbol: "arrow.clockwise", title: "Check Again", action: { [weak self] in self?.start() })]
            }
            return phase == .idle ? [SpotlightItem(id: "check", symbol: "stethoscope", title: "Check", action: { [weak self] in self?.start() })] : []
        }
        var items: [SpotlightItem] = []
        for (index, culprit) in snapshot.topCulprits.enumerated() {
            let canQuit = canQuit(culprit)
            items.append(SpotlightItem(
                id: "culprit-\(culprit.id)", symbol: culprit.kind == .tool ? "terminal" : "gearshape.2",
                // Ordinary apps show their own icon; services and tools a symbol.
                image: culprit.kind == .app ? culprit.bundlePath.map { NSWorkspace.shared.icon(forFile: $0) } : nil,
                title: culprit.name, detail: CheckFormat.cores(culprit.cores), section: index == 0 ? "Busiest" : nil,
                verb: canQuit ? "Quit" : nil, action: canQuit ? { [weak self] in self?.quit(culprit) } : nil))
        }
        items.append(SpotlightItem(id: "again", symbol: "arrow.clockwise", title: "Check Again", separatorAbove: !items.isEmpty,
                                   action: { [weak self] in self?.start() }))
        if case .idle = space {
            items.append(SpotlightItem(id: "bigstuff", symbol: "internaldrive", title: "Find Big Stuff",
                                       detail: snapshot.disk.map { "\(CheckFormat.bytes($0.availableBytes)) free" },
                                       action: { [weak self] in self?.findBigStuff() }))
        }
        let helpers = startupItems.count
        items.append(SpotlightItem(id: "startup", symbol: "power", title: "Starts by Itself",
                                   detail: helpers == 0 ? "nothing extra" : helpers == 1 ? "1 helper" : "\(helpers) helpers",
                                   action: {
                                       if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                                           NSWorkspace.shared.open(url)
                                       }
                                   }))
        items.append(SpotlightItem(id: "activity", symbol: "chart.bar.xaxis", title: "Activity Monitor", action: {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }))
        items.append(contentsOf: bigStuffItems(disk: snapshot.disk))
        return items
    }

    /// The big folders, under their own heading, once Find Big Stuff has been chosen.
    private func bigStuffItems(disk: MacCheck.Disk?) -> [SpotlightItem] {
        let free = disk.map { " · \(CheckFormat.bytes($0.availableBytes)) free" } ?? ""
        switch space {
        case .idle:
            return []
        case .measuring(let found, let total):
            let rows = spaceItems(found)
            let heading = "Big Stuff · measuring \(found.count) of \(total)"
            guard !rows.isEmpty else {
                return [SpotlightItem(id: "bigstuff-wait", symbol: "internaldrive", title: "Measuring folders…", section: heading)]
            }
            return rows.enumerated().map { index, row in var row = row; if index == 0 { row.section = heading }; return row }
        case .done(let found):
            let rows = spaceItems(found)
            guard !rows.isEmpty else {
                return [SpotlightItem(id: "bigstuff-none", symbol: "internaldrive", title: "Nothing big found", section: "Big Stuff" + free)]
            }
            return rows.enumerated().map { index, row in var row = row; if index == 0 { row.section = "Big Stuff" + free }; return row }
        }
    }

    private func spaceItems(_ items: [MacCheck.SpaceItem]) -> [SpotlightItem] {
        items.filter { $0.bytes >= 50_000_000 || $0.status == .noAccess }.prefix(8).map { item in
            SpotlightItem(id: "space-\(item.url.path)", symbol: "folder", title: item.name,
                          detail: item.status == .noAccess ? "needs Full Disk Access" : (item.status == .partial ? "≥ " : "") + CheckFormat.bytes(item.bytes),
                          action: { Dialogs.reveal([item.url]) })
        }
    }

    /// The selected row: what was chosen, or Check Again.
    var effectiveSelection: Int {
        let items = items
        if let selection, items.indices.contains(selection), items[selection].action != nil { return selection }
        return items.firstIndex { $0.id == "again" || $0.id == "check" } ?? items.firstActionable
    }

    func handle(_ key: SpotlightKey) -> Bool {
        if key == .command("."), isSampling {
            cancel()
            return true
        }
        var selected = effectiveSelection
        let used = items.handle(key, selection: &selected)
        if used { selection = selected }
        return used
    }

    private func canQuit(_ culprit: MacCheck.Culprit) -> Bool {
        #if DEBUG
        if let previewQuittable { return previewQuittable.contains(culprit.id) }
        #endif
        return runningApp(for: culprit) != nil
    }

    var symbol: String {
        if isSampling || verdict == nil { return "waveform.path.ecg" }
        switch verdict?.topic {
        case .calm, nil: return "checkmark.circle"
        case .heat: return "thermometer.high"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .battery: return "battery.50percent"
        }
    }

    var headline: String {
        switch phase {
        case .idle: "Check what’s slowing your Mac"
        case .sampling: "Checking your Mac…"
        case .failed: "Couldn’t check your Mac"
        case .done: verdict?.headline ?? ""
        }
    }
}

// MARK: - View

/// Mac Check as Spotlight: the verdict in the bar, the busiest programs and what to do next below.
struct MacCheckView: View {
    @ObservedObject var model: MacCheckModel

    var body: some View {
        let items = model.items
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: model.symbol, panelBelow: !items.isEmpty) {
                ZStack(alignment: .leading) {
                    Text(model.headline)
                        .font(.system(size: Spot.barFont))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(model.headline)
                        .spotlightTransition(.swap)
                }
            } trailing: {
                if model.isSampling {
                    SpotlightRing(fraction: model.progress, cancel: model.cancel).spotlightTransition(.swap)
                }
            }
            if !items.isEmpty {
                SpotlightList {
                    SpotlightItems(items: items, selection: Binding(get: { model.effectiveSelection }, set: { model.selection = $0 }))
                }
                .spotlightTransition(.panel)
            }
        }
        // The result unfolds from the bar; Big Stuff's folders slide in as they're measured.
        .spotlightMotion(model.phase)
        .spotlightMotion(items.map(\.id))
        .spotlightMotion(model.effectiveSelection)
    }
}

// MARK: - Window

final class MacCheckPanel: SpotlightPanel {
    let model = MacCheckModel()

    init() {
        // Results stay up while you go and quit things elsewhere.
        super.init(MacCheckView(model: model), closesWhenInactive: false)
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
        onClose = { [weak self] in self?.model.cancel() }
    }

    override func present() {
        super.present()
        // Each opening is a fresh look, unless one is already running.
        if !model.isSampling { model.start() }
    }
}

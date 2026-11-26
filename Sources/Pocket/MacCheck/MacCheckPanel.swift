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
    @Published var showDetails = false
    @Published private(set) var startupItems: [MacCheck.StartupItem] = []
    @Published private(set) var space: SpaceState = .idle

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

// MARK: - View

struct MacCheckView: View {
    @ObservedObject var model: MacCheckModel
    static let width: CGFloat = 420

    var body: some View {
        MacCheckContent(model: model)
            .frame(width: Self.width)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The window's contents at their natural size, so tests can check they fit.
struct MacCheckContent: View {
    @ObservedObject var model: MacCheckModel
    @State private var detailsHeight: CGFloat = 0
    static let detailsMaximumHeight: CGFloat = 330

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 14) {
                StatusBadge(tone: model.isSampling ? nil : model.verdict?.tone, topic: model.verdict?.topic,
                            progress: model.progress, sampling: model.isSampling)
                headline
            }

            if model.phase == .done, let snapshot = model.snapshot {
                culprits(snapshot)
                detailsToggle
                if model.showDetails {
                    ScrollViewReader { proxy in
                        ScrollView {
                            MacCheckDetails(model: model, snapshot: snapshot)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                        }
                        // Bring the disk section into view when Find Big Stuff starts.
                        .onChange(of: model.isMeasuringSpace) { _, measuring in
                            if measuring { withAnimation(.smooth(duration: 0.5)) { proxy.scrollTo(MacCheckDetails.diskID, anchor: .top) } }
                        }
                    }
                    .scrollIndicators(detailsHeight > Self.detailsMaximumHeight ? .automatic : .never)
                    .frame(height: min(max(detailsHeight, 1), Self.detailsMaximumHeight))
                    // When it scrolls, fade the bottom edge so the cut-off reads as "more below".
                    .mask {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .black.opacity(detailsHeight > Self.detailsMaximumHeight ? 0 : 1)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 28)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            actions
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .animation(.snappy(duration: 0.3), value: model.showDetails)
        .animation(.snappy(duration: 0.3), value: model.phase)
    }

    // MARK: Headline

    @ViewBuilder private var headline: some View {
        VStack(spacing: 6) {
            switch model.phase {
            case .idle, .sampling:
                Text("Watching your Mac for \(Int(model.sampleSeconds)) seconds…")
                    .font(.system(size: 17, weight: .semibold))
                Text("Measuring what each program is doing right now.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text("Couldn’t check your Mac")
                    .font(.system(size: 17, weight: .semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .done:
                if let verdict = model.verdict {
                    Text(verdict.headline)
                        .font(.system(size: 17, weight: .semibold))
                    Text(verdict.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .contentTransition(.opacity)
    }

    // MARK: Culprits

    private func culprits(_ snapshot: MacCheck.Snapshot) -> some View {
        let top = snapshot.topCulprits
        return VStack(alignment: .leading, spacing: 8) {
            Text("Busiest right now")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                if top.isEmpty {
                    Text("Every program is close to idle.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                ForEach(Array(top.enumerated()), id: \.element.id) { index, culprit in
                    if index > 0 { Divider().padding(.leading, 52) }
                    CulpritRow(culprit: culprit, scale: max(top.first?.cpuPercent ?? 100, 100),
                               canQuit: model.runningApp(for: culprit) != nil) { model.quit(culprit) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.55)))
        }
    }

    private var detailsToggle: some View {
        Button {
            model.showDetails.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(model.showDetails ? "Hide Details" : "Heat, Memory, Battery, Disk and Startup")
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(model.showDetails ? 180 : 0))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.showDetails ? "Hide details" : "Show details")
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            if model.isSampling {
                Button("Stop", action: model.cancel)
                    .buttonStyle(PillButtonStyle(filled: false))
                    .keyboardShortcut(.cancelAction)
            } else if model.phase == .idle {
                Button("Check", action: model.start)
                    .buttonStyle(PillButtonStyle(filled: true))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(action: model.start) {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PillButtonStyle(filled: false))
                .keyboardShortcut(.defaultAction)
            }
        }
        .overlay(alignment: .trailing) {
            if model.phase == .done {
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open Activity Monitor")
                .offset(x: 70)
            }
        }
    }
}

// MARK: - Status badge

/// A tinted circle with a symbol for the verdict; a filling ring while sampling.
struct StatusBadge: View {
    var tone: MacCheck.Verdict.Tone?
    var topic: MacCheck.Verdict.Topic?
    var progress: Double
    var sampling: Bool

    private var tint: Color {
        switch tone {
        case .good: .green
        case .note: .blue
        case .warning: .orange
        case nil: Color(hue: 0.6, saturation: 0.7, brightness: 0.95)
        }
    }

    private var symbol: String {
        if sampling || tone == nil { return "waveform.path.ecg" }
        switch topic {
        case .calm, nil: return "checkmark"
        case .heat: return "thermometer.high"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .battery: return "battery.50percent"
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.gradient.opacity(0.16))
            Circle()
                .strokeBorder(tint.opacity(0.18), lineWidth: 3)
            if sampling {
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(AngularGradient(colors: [tint.opacity(0.4), tint], center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(360 * max(progress, 0.01))),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.5)
            }
            Image(systemName: symbol)
                .font(.system(size: 27, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, options: .repeating, isActive: sampling)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 68, height: 68)
        .animation(.smooth(duration: 0.4), value: tone)
    }
}

// MARK: - Culprit row

struct CulpritRow: View {
    let culprit: MacCheck.Culprit
    /// The share of one core that fills the bar.
    let scale: Double
    let canQuit: Bool
    let quit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(culprit.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(CheckFormat.cores(culprit.cores))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Capsule()
                    .fill(.quaternary)
                    .frame(width: 56, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(barColor.gradient)
                            .frame(width: 56 * min(1, culprit.cpuPercent / scale), height: 4)
                    }
            }
            .help("\(Int(culprit.cpuPercent.rounded()))% of one core over the last few seconds")
            if canQuit {
                Button("Quit", action: quit)
                    .buttonStyle(QuitButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        if let explanation = culprit.explanation { return explanation }
        let processes = culprit.processCount == 1 ? "1 process" : "\(culprit.processCount) processes"
        return "\(processes) · \(CheckFormat.memory(culprit.memoryBytes)) memory"
    }

    private var barColor: Color {
        culprit.cpuPercent >= 150 ? .orange : culprit.cpuPercent >= 80 ? .yellow : .teal
    }

    @ViewBuilder private var icon: some View {
        if let bundle = culprit.bundlePath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: bundle))
                .resizable()
                .frame(width: 28, height: 28)
        } else {
            Image(systemName: culprit.kind == .tool ? "terminal" : "gearshape.2")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.quaternary))
        }
    }
}

struct QuitButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(hovering ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule().fill(.quaternary.opacity(hovering ? 1 : 0.8)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

// MARK: - Details

struct MacCheckDetails: View {
    @ObservedObject var model: MacCheckModel
    let snapshot: MacCheck.Snapshot
    static let diskID = "disk"

    var body: some View {
        VStack(spacing: 10) {
            card {
                row("thermometer.medium", "Heat", value: snapshot.thermal.description,
                    status: snapshot.thermal >= .serious ? .orange : snapshot.thermal == .fair ? .yellow : .green)
                Divider().padding(.leading, 40)
                row("memorychip", "Memory", value: memoryText, status: memoryColor)
                if let battery = snapshot.battery {
                    Divider().padding(.leading, 40)
                    row(batterySymbol(battery), "Battery", value: batteryText(battery),
                        status: (battery.healthPercent ?? 100) < 80 ? .yellow : .green)
                }
            }
            disk.id(Self.diskID)
            startup
        }
        .padding(.bottom, 2)
    }

    // MARK: Rows

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.55)))
    }

    private func row(_ symbol: String, _ title: String, value: String, status: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
            if let status {
                Circle().fill(status).frame(width: 7, height: 7)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var memoryText: String {
        let memory = snapshot.memory
        var text = "\(CheckFormat.memory(memory.usedBytes)) of \(CheckFormat.memory(memory.totalBytes)) used"
        if memory.swapUsedBytes > 100_000_000 { text += " · \(CheckFormat.memory(memory.swapUsedBytes)) swap" }
        switch memory.pressure {
        case .normal: text += " · Plenty left"
        case .warning: text += " · Getting tight"
        case .critical: text += " · Nearly full"
        }
        return text
    }

    private var memoryColor: Color {
        switch snapshot.memory.pressure {
        case .normal: .green
        case .warning: .yellow
        case .critical: .orange
        }
    }

    private func batteryText(_ battery: MacCheck.Battery) -> String {
        var parts = ["\(battery.percent)%"]
        if battery.charging {
            parts.append("Charging")
        } else if battery.pluggedIn {
            parts.append("Plugged in")
        } else if let minutes = battery.minutesRemaining {
            parts.append("\(CheckFormat.minutes(minutes)) left")
        }
        if let health = battery.healthPercent { parts.append("Health \(health)%") }
        if let cycles = battery.cycleCount { parts.append("\(cycles) cycles") }
        return parts.joined(separator: " · ")
    }

    private func batterySymbol(_ battery: MacCheck.Battery) -> String {
        if battery.charging { return "battery.100percent.bolt" }
        switch battery.percent {
        case 76...: return "battery.100percent"
        case 51...: return "battery.75percent"
        case 26...: return "battery.50percent"
        default: return "battery.25percent"
        }
    }

    // MARK: Disk

    private var disk: some View {
        card {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Disk").font(.system(size: 13, weight: .medium))
                        Spacer()
                        if let disk = snapshot.disk {
                            Text("\(CheckFormat.bytes(disk.availableBytes)) free of \(CheckFormat.bytes(disk.totalBytes))")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let disk = snapshot.disk {
                        Capsule()
                            .fill(.quaternary)
                            .frame(height: 5)
                            .overlay(alignment: .leading) {
                                GeometryReader { geometry in
                                    Capsule()
                                        .fill((disk.freeFraction < 0.1 ? Color.orange : Color.teal).gradient)
                                        .frame(width: geometry.size.width * (1 - disk.freeFraction))
                                }
                            }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().padding(.leading, 40)
            bigStuff
        }
    }

    @ViewBuilder private var bigStuff: some View {
        switch model.space {
        case .idle:
            Button {
                model.findBigStuff()
            } label: {
                Label("Find Big Stuff", systemImage: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        case .measuring(let found, let total):
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Measuring folders… \(found.count) of \(total)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                spaceRows(found)
            }
        case .done(let items):
            VStack(spacing: 0) {
                spaceRows(items)
                Text("Desktop, Documents, Downloads and media libraries aren’t checked: macOS would ask for permission first. Nothing is deleted from here.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            }
        }
    }

    private func spaceRows(_ items: [MacCheck.SpaceItem]) -> some View {
        let shown = items.filter { $0.bytes >= 50_000_000 || $0.status == .noAccess }.prefix(8)
        return ForEach(Array(shown)) { item in
            HStack(spacing: 10) {
                Color.clear.frame(width: 20, height: 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let note = item.status == .noAccess ? "Needs Full Disk Access to measure" : item.note {
                        Text(note)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if item.status != .noAccess {
                    Text((item.status == .partial ? "≥ " : "") + CheckFormat.bytes(item.bytes))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(item.bytes > 10_000_000_000 ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                }
                Button {
                    Dialogs.reveal([item.url])
                } label: {
                    Image(systemName: "arrow.right.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Show in Finder")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .transition(.opacity)
        }
    }

    // MARK: Startup

    private var startup: some View {
        let items = model.startupItems
        return card {
            row("power", "Starts by itself",
                value: items.isEmpty ? "Nothing extra" : items.count == 1 ? "1 background helper" : "\(items.count) background helpers")
            ForEach(items.prefix(6)) { item in
                HStack(spacing: 10) {
                    Color.clear.frame(width: 20, height: 1)
                    Text(item.name)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.disabled {
                        Text("off").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    Text(item.scope.rawValue)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Button {
                        Dialogs.reveal([item.url])
                    } label: {
                        Image(systemName: "arrow.right.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Show its file in Finder")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            HStack {
                if items.count > 6 {
                    Text("and \(items.count - 6) more")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("Login Items Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
    }
}

// MARK: - Window

final class MacCheckPanel: Panel, NSWindowDelegate {
    let model = MacCheckModel()

    init() {
        super.init(title: "Mac Check", size: NSSize(width: MacCheckView.width, height: 320), resizable: false)
        window?.delegate = self
        window?.hidesOnDeactivate = false
        let hosting = NSHostingView(rootView: MacCheckView(model: model))
        // Like Speed Test, the window follows its content's size.
        hosting.sizingOptions = [.intrinsicContentSize, .minSize, .maxSize]
        setContent(hosting)
    }

    override func present() {
        super.present()
        // Each opening is a fresh look, unless one is already running.
        if !model.isSampling { model.start() }
    }

    func windowWillClose(_ notification: Notification) {
        model.cancel()
    }
}

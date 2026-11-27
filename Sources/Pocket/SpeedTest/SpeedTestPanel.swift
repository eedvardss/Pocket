import Cocoa
import PocketCore
import SwiftUI

@MainActor
final class SpeedTestModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var progress = SpeedTest.Progress()
    @Published private(set) var result: SpeedTest.Result?
    @Published private(set) var errorMessage: String?
    @Published private(set) var history: [SpeedTest.Result]

    private let test: SpeedTest
    private let toolAvailable: Bool
    private static let historyKey = "speedTestHistory"
    static let historyLimit = 10

    /// `history` overrides the saved results (for tests).
    init(test: SpeedTest = SpeedTest(), toolAvailable: Bool = SpeedTest.isAvailable, history: [SpeedTest.Result]? = nil) {
        self.test = test
        self.toolAvailable = toolAvailable
        self.history = history ?? (UserDefaults.standard.data(forKey: Self.historyKey))
            .flatMap { try? JSONDecoder().decode([SpeedTest.Result].self, from: $0) } ?? []
        result = self.history.first
    }

    func start() {
        guard !running else { return }
        guard toolAvailable else {
            errorMessage = "This Mac doesn’t have Apple’s networkQuality tool."
            return
        }
        running = true
        errorMessage = nil
        result = nil
        progress = SpeedTest.Progress()
        Task {
            defer { running = false }
            do {
                let finished = try await test.run(mode: .parallel) { update in
                    Task { @MainActor in self.progress = update }
                }
                result = finished
                history.insert(finished, at: 0)
                history = Array(history.prefix(Self.historyLimit))
                if let data = try? JSONEncoder().encode(history) {
                    UserDefaults.standard.set(data, forKey: Self.historyKey)
                }
            } catch is CancellationError {
                result = history.first
            } catch {
                errorMessage = describe(error)
            }
        }
    }

    func stop() {
        test.cancel()
    }

    #if DEBUG
    /// Shows a mid-test state without running a test (snapshot tests).
    func preview(progress: SpeedTest.Progress) {
        running = true
        self.progress = progress
    }
    #endif

    // MARK: What the big numbers show

    var download: Double? { running ? progress.downloadMbps : result?.downloadMbps }
    var upload: Double? { running ? progress.uploadMbps : result?.uploadMbps }
    var responsiveness: Double? { running ? progress.responsivenessRPM.map(Double.init) : result?.responsivenessRPM }
}

// MARK: - Formatting

enum SpeedFormat {
    /// "239", "48.5" or "1.24" (Gbps above 1000 Mbps), with its unit.
    static func speed(_ mbps: Double?) -> (value: String, unit: String) {
        guard let mbps else { return ("–", "Mbps") }
        if mbps >= 1000 { return (String(format: "%.2f", mbps / 1000), "Gbps") }
        if mbps >= 100 { return (String(format: "%.0f", mbps), "Mbps") }
        return (String(format: "%.1f", mbps), "Mbps")
    }

    static func data(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - View

/// Speed Test as Spotlight: the speeds in the bar, live while testing; the rest of the result and the one
/// action below.
struct SpeedTestView: View {
    @ObservedObject var model: SpeedTestModel

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "gauge.with.dots.needle.67percent", panelBelow: !model.running) {
                ZStack(alignment: .leading) {
                    if model.download == nil, !model.running {
                        SpotlightBarText(text: "Test your connection").foregroundStyle(.secondary)
                            .spotlightTransition(.swap)
                    } else {
                        speeds.spotlightTransition(.swap)
                    }
                }
            } trailing: {
                if model.running { SpotlightRing(fraction: nil, cancel: model.stop).spotlightTransition(.swap) }
            }
            if !model.running {
                SpotlightList {
                    if let error = model.errorMessage {
                        SpotlightRow(symbol: "exclamationmark.triangle", title: error)
                    } else if let result = model.result {
                        SpotlightRow(symbol: "timer", title: result.idleLatencyMs.map { "Ping \(Int($0.rounded())) ms" } ?? "Ping –",
                                     detail: result.rating.map { "Responsiveness \($0.capitalized)" })
                    }
                    let first = model.result == nil && model.errorMessage == nil
                    SpotlightRow(symbol: first ? "play" : "arrow.clockwise", title: first ? "Start Test" : "Test Again",
                                 hint: "↩", selected: true, action: model.start)
                }
                .spotlightTransition(.panel)
            }
        }
        // Starting folds the panel back into the bar; the result unfolds from it.
        .spotlightMotion(model.running)
        .spotlightMotion(model.errorMessage)
    }

    /// Download big, upload beside it; dashes until there is a number.
    private var speeds: some View {
        let down = SpeedFormat.speed(model.download), up = SpeedFormat.speed(model.upload)
        return HStack(alignment: .firstTextBaseline, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "arrow.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
                Text(down.value).font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(model.download == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                Text(down.unit).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                Text(up.value).font(.system(size: 21, weight: .medium, design: .rounded))
                    .foregroundStyle(model.upload == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                Text(up.unit).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(.smooth(duration: 0.5), value: model.download)
        .animation(.smooth(duration: 0.5), value: model.upload)
        .lineLimit(1)
    }
}

final class SpeedTestPanel: SpotlightPanel {
    let model = SpeedTestModel()

    init() {
        // Keeps showing results when you switch to another app.
        super.init(SpeedTestView(model: model), closesWhenInactive: false)
        onKey = { [weak self] key in
            guard let self else { return false }
            if key == .enter, !self.model.running { self.model.start(); return true }
            if key == .command("."), self.model.running { self.model.stop(); return true }
            return false
        }
        onClose = { [weak self] in self?.model.stop() }
    }
}

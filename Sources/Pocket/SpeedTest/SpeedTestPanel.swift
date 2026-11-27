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
    }

    /// Each opening starts fresh, unless a test is still running.
    func prepareForOpen() {
        guard !running else { return }
        result = nil
        errorMessage = nil
        progress = SpeedTest.Progress()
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
                result = nil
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

    /// Shows a finished test (snapshot tests).
    func preview(result: SpeedTest.Result) {
        running = false
        self.result = result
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

/// Speed Test as one capsule: the round button on the left starts a test (it becomes the progress ring
/// while testing, hover × stops it, then ↻ tests again), and the speeds and ping fill the bar. No panel.
struct SpeedTestView: View {
    @ObservedObject var model: SpeedTestModel

    var body: some View {
        SpotlightBar(symbol: nil, panelBelow: false) {
            HStack(spacing: 16) {
                control
                ZStack(alignment: .leading) {
                    if let error = model.errorMessage {
                        SpotlightBarText(text: error, size: 17).foregroundStyle(.secondary)
                            .spotlightTransition(.swap)
                    } else if model.download == nil, !model.running {
                        SpotlightBarText(text: "Test your connection").foregroundStyle(.secondary)
                            .spotlightTransition(.swap)
                    } else {
                        speeds.spotlightTransition(.swap)
                    }
                }
            }
        }
        .spotlightMotion(model.running)
        .spotlightMotion(model.result == nil)
        .spotlightMotion(model.errorMessage)
    }

    @ViewBuilder private var control: some View {
        ZStack {
            if model.running {
                SpotlightRing(fraction: nil, cancel: model.stop)
                    .frame(width: 30, height: 30)
                    .spotlightTransition(.swap)
            } else {
                SpotlightBarButton(symbol: model.result == nil && model.errorMessage == nil ? "play.circle.fill" : "arrow.clockwise.circle.fill",
                                   help: model.result == nil ? "Start (↩)" : "Test again (↩)", action: model.start)
                    .spotlightTransition(.swap)
            }
        }
        .frame(width: 32)
    }

    /// Download big, upload and ping beside it, each with a small unit; dashes until there is a number.
    /// Digits keep their width and baseline as they change.
    private var speeds: some View {
        let down = SpeedFormat.speed(model.download), up = SpeedFormat.speed(model.upload)
        let ping = model.running ? nil : model.result?.idleLatencyMs
        return HStack(alignment: .firstTextBaseline, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "arrow.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
                Text(down.value).font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(model.download == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                Text(down.unit).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
            secondary(symbol: "arrow.up", value: up.value, unit: up.unit, known: model.upload != nil)
            if let ping {
                secondary(symbol: "timer", value: String(Int(ping.rounded())), unit: "ms", known: true)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    private func secondary(symbol: String, value: String, unit: String, known: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 21, weight: .medium, design: .rounded))
                .foregroundStyle(known ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            Text(unit).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

final class SpeedTestPanel: SpotlightPanel {
    let model = SpeedTestModel()

    init() {
        super.init(SpeedTestView(model: model))
        onKey = { [weak self] key in
            guard let self else { return false }
            if key == .enter, !self.model.running { self.model.start(); return true }
            if key == .command("."), self.model.running { self.model.stop(); return true }
            return false
        }
        // Closing doesn't stop a running test; reopening shows it.
    }

    override func present() {
        model.prepareForOpen()
        super.present()
    }
}

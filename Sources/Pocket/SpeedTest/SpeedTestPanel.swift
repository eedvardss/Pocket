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

struct SpeedTestView: View {
    @ObservedObject var model: SpeedTestModel

    static let width: CGFloat = 400

    var body: some View {
        // The window grows and shrinks with its contents (results, history).
        SpeedTestContent(model: model)
            .frame(width: Self.width)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The window's contents at their natural size, so tests can check they fit.
struct SpeedTestContent: View {
    @ObservedObject var model: SpeedTestModel

    var body: some View {
        VStack(spacing: 22) {
            SpeedGauge(
                primary: model.download ?? 0,
                secondary: model.upload ?? 0,
                hasValue: model.download != nil,
                active: model.running
            )
            .animation(.smooth(duration: 0.7), value: model.download)
            .animation(.smooth(duration: 0.7), value: model.upload)

            stats

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actionButton
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 24)
        .animation(.snappy(duration: 0.25), value: model.running)
    }

    // MARK: Stats

    /// One quiet row: label above, number below, hairlines between.
    private var stats: some View {
        HStack(spacing: 0) {
            stat("Download", dot: .cyan, value: model.download.map { SpeedFormat.speed($0).value },
                 unit: model.download.map { SpeedFormat.speed($0).unit } ?? "Mbps")
            divider
            stat("Upload", dot: .pink, value: model.upload.map { SpeedFormat.speed($0).value },
                 unit: model.upload.map { SpeedFormat.speed($0).unit } ?? "Mbps")
            divider
            stat("Ping", value: (model.running ? nil : model.result?.idleLatencyMs).map { String(Int($0.rounded())) }, unit: "ms")
            divider
            // Live round trips per minute while testing; Apple's rating once finished.
            if !model.running, let rating = model.result?.rating {
                stat("Response", value: rating, unit: "", valueTint: ratingColor(rating))
                    .help("Responsiveness under load: \(Int((model.result?.responsivenessRPM ?? 0).rounded())) round trips per minute")
            } else {
                stat("Response", value: model.responsiveness.map { String(Int($0.rounded())) }, unit: "RPM")
                    .help("Responsiveness under load, in round trips per minute (higher is better)")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var divider: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .padding(.vertical, 4)
    }

    private func stat(_ title: String, dot: Color? = nil, value: String?, unit: String, valueTint: Color? = nil) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                if let dot {
                    Circle().fill(dot).frame(width: 6, height: 6)
                }
                Text(title)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "–")
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(value == nil ? AnyShapeStyle(.tertiary) : valueTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
                if value != nil, !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func ratingColor(_ rating: String?) -> Color {
        switch rating?.lowercased() {
        case "high": .green
        case "medium": .orange
        case "low": .red
        default: .teal
        }
    }

    // MARK: Button

    @ViewBuilder private var actionButton: some View {
        if model.running {
            Button("Stop", action: model.stop)
                .buttonStyle(PillButtonStyle(filled: false))
                .keyboardShortcut(.cancelAction)
        } else if model.result == nil {
            Button("Start", action: model.start)
                .buttonStyle(PillButtonStyle(filled: true))
                .keyboardShortcut(.defaultAction)
        } else {
            Button(action: model.start) {
                Label("Test Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(PillButtonStyle(filled: false))
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// A capsule button: the gauge's gradient when filled, a soft tint otherwise.
struct PillButtonStyle: ButtonStyle {
    var filled: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: 168, height: 40)
            .background {
                if filled {
                    Capsule().fill(LinearGradient(
                        colors: [Color(hue: 0.53, saturation: 0.85, brightness: 0.92), Color(hue: 0.62, saturation: 0.85, brightness: 0.98),
                                 Color(hue: 0.71, saturation: 0.7, brightness: 0.95)],
                        startPoint: .leading, endPoint: .trailing))
                        .shadow(color: Color(hue: 0.62, saturation: 0.85, brightness: 1).opacity(0.35), radius: 10, y: 3)
                } else {
                    Capsule().fill(.quaternary.opacity(hovering ? 1 : 0.7))
                }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

final class SpeedTestPanel: Panel, NSWindowDelegate {
    let model = SpeedTestModel()

    init() {
        super.init(title: "Speed Test", size: NSSize(width: SpeedTestView.width, height: 300), resizable: false)
        window?.delegate = self
        // Keep showing results when you switch to another app.
        window?.hidesOnDeactivate = false
        let hosting = NSHostingView(rootView: SpeedTestView(model: model))
        // Unlike other panels, this window follows its content's size.
        hosting.sizingOptions = [.intrinsicContentSize, .minSize, .maxSize]
        setContent(hosting)
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
    }
}

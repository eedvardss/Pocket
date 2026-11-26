import AppKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// Renders the Mac Check window in its main states and checks it fits. Set POCKET_RENDER_OUT to save PNGs.
@MainActor
final class MacCheckSnapshots: XCTestCase {
    static let busy = MacCheck.Snapshot(
        culprits: [
            MacCheck.Culprit(id: "/Applications/Xcode.app", name: "Xcode", kind: .app, bundlePath: "/Applications/Xcode.app",
                             cpuPercent: 286, memoryBytes: 6_400_000_000, processCount: 7),
            MacCheck.Culprit(id: "service:Spotlight", name: "Spotlight", kind: .system, cpuPercent: 64, memoryBytes: 300_000_000,
                             processCount: 4, explanation: "Indexing files so search can find them. It stops by itself.", isTemporaryWork: true),
            MacCheck.Culprit(id: "tool:Node.js", name: "Node.js", kind: .tool, cpuPercent: 31, memoryBytes: 900_000_000, processCount: 3),
        ],
        thermal: .fair,
        memory: MacCheck.Memory(pressure: .normal, totalBytes: 48 << 30, usedBytes: 21 << 30, swapUsedBytes: 0),
        battery: MacCheck.Battery(percent: 46, charging: false, pluggedIn: false, minutesRemaining: 96, cycleCount: 202, healthPercent: 93),
        disk: MacCheck.Disk(totalBytes: 2_000_000_000_000, availableBytes: 512_000_000_000),
        coreCount: 18)

    static let calm = MacCheck.Snapshot(
        culprits: [MacCheck.Culprit(id: "/Applications/Safari.app", name: "Safari", kind: .app, bundlePath: "/Applications/Safari.app",
                                    cpuPercent: 14, memoryBytes: 1_200_000_000, processCount: 9)],
        thermal: .nominal,
        memory: MacCheck.Memory(pressure: .normal, totalBytes: 48 << 30, usedBytes: 14 << 30, swapUsedBytes: 0),
        battery: nil, disk: MacCheck.Disk(totalBytes: 1_000_000_000_000, availableBytes: 700_000_000_000), coreCount: 10)

    static let startup = (1...9).map { index in
        MacCheck.StartupItem(label: "com.example.helper\(index)", name: "Example Helper \(index)", scope: index < 7 ? .user : .allUsers,
                             url: URL(fileURLWithPath: "/tmp/\(index).plist"), runsAtLoad: true, disabled: index == 3)
    }

    static let space: [MacCheck.SpaceItem] = [
        .init(name: "Applications", url: URL(fileURLWithPath: "/Applications"), bytes: 61_000_000_000, status: .partial, note: "Apps installed for everyone"),
        .init(name: "Xcode build files", url: URL(fileURLWithPath: "/tmp/a"), bytes: 23_400_000_000, status: .measured, note: "Xcode makes these again when needed"),
        .init(name: "iPhone simulators", url: URL(fileURLWithPath: "/tmp/b"), bytes: 9_100_000_000, status: .measured),
        .init(name: "App caches", url: URL(fileURLWithPath: "/tmp/c"), bytes: 4_300_000_000, status: .measured, note: "Apps make these again when needed"),
        .init(name: "Trash", url: URL(fileURLWithPath: "/tmp/d"), bytes: 0, status: .noAccess),
    ]

    private func render(_ model: MacCheckModel, _ name: String, dark: Bool) throws {
        let view = MacCheckView(model: model)
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(dark ? Color(white: 0.12) : Color(white: 0.96))
        // Let the details measure themselves.
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let size = hosting.fittingSize
        XCTAssertGreaterThan(size.height, 150)
        guard let folder = ProcessInfo.processInfo.environment["POCKET_RENDER_OUT"] else { return }
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("maccheck-\(name)-\(dark ? "dark" : "light").png"))
    }

    func testStates() throws {
        for dark in [false, true] {
            let sampling = MacCheckModel()
            sampling.previewSampling(progress: 0.6)
            try render(sampling, "sampling", dark: dark)

            let busy = MacCheckModel()
            busy.preview(Self.busy, startup: Self.startup)
            try render(busy, "busy", dark: dark)

            let calm = MacCheckModel()
            calm.preview(Self.calm)
            try render(calm, "calm", dark: dark)

            let details = MacCheckModel()
            details.preview(Self.busy, startup: Self.startup, space: .done(Self.space))
            details.showDetails = true
            try render(details, "details", dark: dark)
        }
    }

    func testFitsInEveryState() {
        let width = MacCheckView.width
        func fits(_ model: MacCheckModel, _ name: String) {
            let size = NSHostingController(rootView: MacCheckContent(model: model)).sizeThatFits(in: CGSize(width: width, height: 100_000))
            XCTAssertLessThanOrEqual(size.width, width, "\(name) is too wide")
            XCTAssertLessThanOrEqual(size.height, 720, "\(name) is too tall: \(size.height)pt")
        }
        let sampling = MacCheckModel()
        sampling.previewSampling(progress: 0.3)
        fits(sampling, "sampling")
        let busy = MacCheckModel()
        busy.preview(Self.busy, startup: Self.startup, space: .done(Self.space))
        fits(busy, "busy")
        busy.showDetails = true
        fits(busy, "details")
        let long = MacCheckModel()
        var snapshot = Self.busy
        snapshot.culprits[0].name = "An App With An Extraordinarily Long Name That Keeps Going"
        long.preview(snapshot)
        fits(long, "long name")
    }

    func testQuitIsOfferedOnlyForOrdinaryApps() throws {
        let model = MacCheckModel()
        let spotlight = Self.busy.culprits[1]
        XCTAssertNil(model.runningApp(for: spotlight), "system services can't be quit from here")
        let node = Self.busy.culprits[2]
        XCTAssertNil(model.runningApp(for: node), "command-line tools can't be quit from here")
        // Finder is a regular running app but is never offered.
        let finder = MacCheck.Culprit(id: "/System/Library/CoreServices/Finder.app", name: "Finder", kind: .app,
                                      bundlePath: "/System/Library/CoreServices/Finder.app", cpuPercent: 50, memoryBytes: 1, processCount: 1)
        XCTAssertNil(model.runningApp(for: finder))
        // An app that isn't running has nothing to quit.
        let missing = MacCheck.Culprit(id: "/Applications/Nope.app", name: "Nope", kind: .app, bundlePath: "/Applications/Nope.app",
                                       cpuPercent: 50, memoryBytes: 1, processCount: 1)
        XCTAssertNil(model.runningApp(for: missing))
    }

    func testSamplingFindsAResultWithAFakeSampler() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            func next() -> Int { lock.withLock { calls += 1; return calls } }
        }
        let counter = Counter()
        let model = MacCheckModel(sampleSeconds: 0.2) {
            // First call: little CPU; second: a lot, as if the tool worked hard in between.
            let call = counter.next()
            return [MacCheck.ProcessSample(pid: 4242, ppid: 1, uid: 501, memoryBytes: 1 << 30, cpuSeconds: call == 1 ? 10 : 10.6,
                                           path: "/usr/local/bin/ffmpeg")]
        }
        model.start()
        for _ in 0..<100 where model.phase != .done { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.phase, .done)
        let top = try XCTUnwrap(model.snapshot?.culprits.first)
        XCTAssertEqual(top.name, "FFmpeg")
        XCTAssertGreaterThan(top.cpuPercent, 150)
        XCTAssertEqual(model.verdict?.headline.hasPrefix("FFmpeg is using about"), true)
    }
}

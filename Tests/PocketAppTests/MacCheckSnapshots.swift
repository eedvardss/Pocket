import AppKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// Mac Check's rows in its main states, that it fits, and its design renders (offscreen, POCKET_DESIGN_OUT).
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

    func testRowsForABusyMac() {
        let model = MacCheckModel()
        model.preview(Self.busy, startup: Self.startup)
        let items = model.items
        XCTAssertEqual(items.prefix(3).map(\.title), ["Xcode", "Spotlight", "Node.js"])
        XCTAssertEqual(items.first?.section, "Busiest")
        XCTAssertNil(items[1].action, "system services are information only")
        XCTAssertEqual(items.dropFirst(3).map(\.title), ["Check Again", "Find Big Stuff", "Starts by Itself", "Activity Monitor"])
        XCTAssertEqual(items.first { $0.id == "startup" }?.detail, "9 helpers")
        XCTAssertTrue(items.allSatisfy { $0.tint == nil }, "monochrome")
        XCTAssertNotNil(items[0].image, "an app shows its own icon")
        XCTAssertNil(items[1].image, "a service shows a symbol")
    }

    func testQuittableAppsSayQuitAndCheckAgainStaysSelected() {
        let model = MacCheckModel()
        model.previewQuittable = [Self.busy.culprits[0].id]
        model.preview(Self.busy, startup: Self.startup)
        let items = model.items
        XCTAssertEqual(model.effectiveSelection, items.firstIndex { $0.id == "again" })
        XCTAssertEqual(items.hint(0, selection: model.effectiveSelection), "Quit  ⌘1")
        XCTAssertEqual(items.hint(0, selection: 0), "Quit  ↩")
        XCTAssertTrue(model.handle(.down))
        XCTAssertEqual(items[model.effectiveSelection].id, "bigstuff")
        XCTAssertTrue(model.handle(.up))
        XCTAssertTrue(model.handle(.up))
        XCTAssertEqual(model.effectiveSelection, 0, "up from Check Again reaches the quittable app, skipping services")
    }

    func testBigStuffListsUnderFindBigStuff() {
        let model = MacCheckModel()
        model.preview(Self.calm, space: .done(Self.space))
        let items = model.items
        XCTAssertNil(items.first { $0.id == "bigstuff" }, "Find Big Stuff makes way for its results")
        let start = try! XCTUnwrap(items.firstIndex { $0.section?.hasPrefix("Big Stuff") == true })
        XCTAssertEqual(items[start].section, "Big Stuff · 700 GB free")
        XCTAssertEqual(items[start...].prefix(5).map(\.title), ["Applications", "Xcode build files", "iPhone simulators", "App caches", "Trash"])
        XCTAssertEqual(model.items.first { $0.title == "Trash" }?.detail, "needs Full Disk Access")
        XCTAssertEqual(model.items.first { $0.title == "Applications" }?.detail?.hasPrefix("≥ "), true)
    }

    func testSamplingShowsOnlyTheBar() {
        let model = MacCheckModel()
        model.previewSampling(progress: 0.4)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.headline, "Checking your Mac…")
    }

    func testFitsInEveryState() {
        func fits(_ model: MacCheckModel, _ name: String) {
            let size = SpotlightRendering.size(MacCheckView(model: model))
            XCTAssertEqual(size.width, Spot.width, accuracy: 0.5, "\(name) width")
            XCTAssertLessThanOrEqual(size.height, 860, "\(name) is too tall: \(size.height)pt")
        }
        let sampling = MacCheckModel()
        sampling.previewSampling(progress: 0.3)
        fits(sampling, "sampling")
        let busy = MacCheckModel()
        busy.preview(Self.busy, startup: Self.startup, space: .done(Self.space))
        fits(busy, "busy with big stuff")
        let long = MacCheckModel()
        var snapshot = Self.busy
        snapshot.culprits[0].name = "An App With An Extraordinarily Long Name That Keeps Going"
        long.preview(snapshot)
        fits(long, "long name")
    }

    func testDesignRenders() throws {
        let sampling = MacCheckModel()
        sampling.previewSampling(progress: 0.6)
        let busy = MacCheckModel()
        busy.preview(Self.busy, startup: Self.startup)
        let calm = MacCheckModel()
        calm.preview(Self.calm)
        let measuring = MacCheckModel()
        measuring.preview(Self.calm, space: .measuring(Array(Self.space.prefix(2)), total: 12))
        let space = MacCheckModel()
        space.preview(Self.busy, startup: Self.startup, space: .done(Self.space))
        // Shown as they'd be with Xcode running: its own icon and Quit.
        for model in [busy, space] {
            model.previewQuittable = [Self.busy.culprits[0].id]
        }
        try SpotlightRendering.renderTool("Mac Check", states: [
            ("1 checking", false, AnyView(MacCheckView(model: sampling))),
            ("2 busy", true, AnyView(MacCheckView(model: busy))),
            ("3 calm", false, AnyView(MacCheckView(model: calm))),
            ("4 measuring folders", false, AnyView(MacCheckView(model: measuring))),
            ("5 big stuff", false, AnyView(MacCheckView(model: space))),
        ], canvas: CGSize(width: 960, height: 980), readme: ["2 busy": "mac-check"])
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

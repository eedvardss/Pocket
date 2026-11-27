import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// The Spotlight kit's keyboard rules, the smaller tools' states, and their design renders (offscreen only).
@MainActor
final class SpotlightToolTests: XCTestCase {
    // MARK: Kit

    private func items(_ actions: [Bool]) -> [SpotlightItem] {
        actions.enumerated().map { index, acts in
            SpotlightItem(id: "\(index)", symbol: "circle", title: "Row \(index)", action: acts ? {} : nil)
        }
    }

    func testHintsNumberOnlyRowsThatDoSomething() {
        let list = items([false, true, true, false, true])
        XCTAssertEqual((0..<5).map { list.hint($0, selection: 1) }, [nil, "↩", "⌘2", nil, "⌘3"])
        var verbs = list
        verbs[4].verb = "Quit"
        XCTAssertEqual(verbs.hint(4, selection: 1), "Quit  ⌘3")
    }

    func testArrowsSkipInformationRows() {
        let list = items([false, true, false, true])
        var selection = 1
        XCTAssertTrue(list.handle(.down, selection: &selection))
        XCTAssertEqual(selection, 3)
        XCTAssertTrue(list.handle(.down, selection: &selection))
        XCTAssertEqual(selection, 3, "stays on the last row")
        XCTAssertTrue(list.handle(.up, selection: &selection))
        XCTAssertEqual(selection, 1)
        XCTAssertTrue(list.handle(.up, selection: &selection))
        XCTAssertEqual(selection, 1, "never lands on an information row")
    }

    func testCommandNumbersRunTheNthAction() {
        var ran: [String] = []
        let list = ["a", "b", "c"].map { name in SpotlightItem(id: name, symbol: "circle", title: name, action: { ran.append(name) }) }
        var selection = 0
        XCTAssertTrue(list.handle(.command("3"), selection: &selection))
        XCTAssertTrue(list.handle(.enter, selection: &selection))
        XCTAssertFalse(list.handle(.command("4"), selection: &selection))
        XCTAssertFalse(list.handle(.escape, selection: &selection), "Esc is the window's: it closes")
        XCTAssertEqual(ran, ["c", "a"])
    }

    func testWindowsAreTransparentWithoutTitleBars() {
        let panel = SpotlightPanel(Text("x"))
        let window = try! XCTUnwrap(panel.window)
        XCTAssertFalse(window.styleMask.contains(.titled))
        XCTAssertFalse(window.isOpaque)
        XCTAssertFalse(window.isVisible, "creating a panel never shows it")
        SpotlightRendering.assertNothingOnScreen()
    }

    // MARK: Launcher

    private func launcher() -> LauncherModel {
        let model = LauncherModel()
        model.tools = ["Download", "Blackout", "Convert", "Sketch", "Lyrics", "Speed Test", "Mac Check", "Screenshots"].map { title in
            LauncherModel.Item(symbol: LauncherTests.symbols[title] ?? "circle", title: title) {}
        }
        model.switches = [LauncherModel.Item(symbol: "keyboard", title: "Lock Keyboard") {},
                          LauncherModel.Item(symbol: "textformat", title: "Clean Copied Text") {},
                          LauncherModel.Item(symbol: "power", title: "Quit Pocket", hint: "⌘Q") {}]
        return model
    }

    func testLauncherKeys() {
        var quit = false
        let model = launcher()
        model.quit = { quit = true }
        XCTAssertTrue(model.handle(.up))
        XCTAssertEqual(model.selection, 0)
        for _ in 0..<20 { _ = model.handle(.down) }
        XCTAssertEqual(model.selection, model.items.count - 1)
        XCTAssertTrue(model.handle(.command("q")))
        XCTAssertTrue(quit)
        XCTAssertFalse(model.handle(.escape))
    }

    // MARK: Convert

    func testConvertSuggestsFormats() {
        let model = ConvertModel()
        XCTAssertTrue(model.suggestions.isEmpty, "nothing to offer before a file is chosen")
        model.file = URL(fileURLWithPath: "/tmp/Holiday clip.mov")
        XCTAssertEqual(model.suggestions, ["png", "jpg", "pdf", "mp4", "mp3"])
        model.format = "m"
        XCTAssertEqual(model.suggestions.first, "m4a")
        XCTAssertTrue(model.suggestions.allSatisfy { $0.contains("m") })
        model.format = ".GIF"
        XCTAssertEqual(model.suggestions.first, "gif")
        model.format = "xyz"
        XCTAssertEqual(model.suggestions, ["xyz"], "an unknown format is still offered: the converter may know it")
        model.file = URL(fileURLWithPath: "/tmp/photo.png")
        model.format = "pn"
        XCTAssertFalse(model.suggestions.contains("png"), "not the format it already is")
    }

    // MARK: Speed Test

    static let speed = SpeedTest.Result(date: Date(), mode: .parallel, downloadMbps: 239.02, uploadMbps: 59.88, responsivenessRPM: 479,
                                        rating: "Medium", idleLatencyMs: 31.4, interfaceType: "wifi", interfaceName: "en0",
                                        server: "edge.aaplimg.com", bytesTransferred: 312_700_000)

    // MARK: Sizes

    func testEveryToolIsSpotlightWidth() {
        let speed = SpeedTestModel(toolAvailable: true, history: [Self.speed])
        let fast = SpeedTestModel(toolAvailable: true, history: [])
        fast.preview(progress: SpeedTest.Progress(downloadMbps: 9_876.5, uploadMbps: 8_765.4, responsivenessRPM: 540))
        let convert = ConvertModel()
        convert.file = URL(fileURLWithPath: "/tmp/a-file-with-an-extremely-long-name-that-should-truncate-somewhere-in-the-middle.mov")
        let state = KeyboardLockState()
        let blackout = BlackoutModel()
        let views: [(String, AnyView)] = [
            ("speed result", AnyView(SpeedTestView(model: speed))),
            ("speed fast", AnyView(SpeedTestView(model: fast))),
            ("convert", AnyView(ConvertView(model: convert))),
            ("keyboard", AnyView(KeyboardLockView(state: state, unlock: {}))),
            ("blackout", AnyView(BlackoutChooserView(model: blackout))),
        ]
        for (name, view) in views {
            XCTAssertEqual(SpotlightRendering.size(view).width, Spot.width, accuracy: 0.5, name)
        }
        XCTAssertEqual(SpotlightRendering.size(LauncherView(model: launcher())).width, LauncherView.width, accuracy: 0.5)
    }

    // MARK: Renders

    func testDesignRenders() throws {
        guard ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] != nil else { return }

        let launcher = launcher()
        launcher.cleanTextOn = true
        try SpotlightRendering.renderTool("Menu bar", states: [("1 menu", true, AnyView(LauncherView(model: launcher)))],
                                          canvas: CGSize(width: 960, height: 760), top: 20)

        let empty = ConvertModel()
        let chosen = ConvertModel()
        chosen.file = URL(fileURLWithPath: "/tmp/Holiday clip.mov")
        let typed = ConvertModel()
        typed.file = URL(fileURLWithPath: "/tmp/Holiday clip.mov")
        typed.format = "g"
        try SpotlightRendering.renderTool("Convert", states: [
            ("1 choose a file", false, AnyView(ConvertView(model: empty))),
            ("2 file chosen", true, AnyView(ConvertView(model: chosen))),
            ("3 typing a format", false, AnyView(ConvertView(model: typed))),
        ])

        let ready = SpeedTestModel(toolAvailable: true, history: [])
        let running = SpeedTestModel(toolAvailable: true, history: [])
        running.preview(progress: SpeedTest.Progress(downloadMbps: 96.4, uploadMbps: 31.2, responsivenessRPM: 540))
        let result = SpeedTestModel(toolAvailable: true, history: [Self.speed])
        try SpotlightRendering.renderTool("Speed Test", states: [
            ("1 ready", false, AnyView(SpeedTestView(model: ready))),
            ("2 testing", false, AnyView(SpeedTestView(model: running))),
            ("3 result", true, AnyView(SpeedTestView(model: result))),
        ])

        let state = KeyboardLockState()
        state.remaining = 87
        try SpotlightRendering.renderTool("Lock Keyboard", states: [("1 locked", true, AnyView(KeyboardLockView(state: state, unlock: {})))])

        try renderBlackout()
    }

    private func renderBlackout() throws {
        let chooser = BlackoutModel()
        // The open document: a synthetic page with the toolbar floating below it, as in its window.
        let pdf = PDFDocument()
        for _ in 0..<3 { pdf.insert(PDFPage(), at: pdf.pageCount) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-blackout-\(UUID().uuidString).pdf")
        XCTAssertTrue(pdf.write(to: url))
        defer { try? FileManager.default.removeItem(at: url) }
        let loaded = BlackoutModel()
        loaded.load({ try RedactionDocument(url: url) }, source: url)
        let deadline = Date().addingTimeInterval(5)
        while loaded.image == nil, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        loaded.setBoxes([CGRect(x: 0.12, y: 0.2, width: 0.5, height: 0.05)])
        let page = ZStack {
            Color(white: 0.16)
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    Color.white
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Invoice 2026-114").font(.system(size: 22, weight: .bold))
                        Text("Bill to").foregroundStyle(.secondary)
                        Rectangle().fill(.black).frame(width: 260, height: 18)
                        Text("Garden supplies, 3 items")
                        Text("Total due 128.40")
                    }
                    .foregroundStyle(.black)
                    .padding(36)
                }
                .frame(width: 420, height: 440)
                .padding(.top, 24)
                BlackoutToolbar(model: loaded).frame(height: BlackoutView.toolbarHeight)
            }
        }
        .frame(width: 640, height: 540)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        try SpotlightRendering.renderTool("Blackout", states: [
            ("1 choose", true, AnyView(BlackoutChooserView(model: chooser))),
            ("2 document open", false, AnyView(page)),
        ], top: 70)
    }
}

enum LauncherTests {
    static let symbols = ["Download": "arrow.down.circle", "Blackout": "eye.slash", "Convert": "arrow.triangle.2.circlepath",
                          "Sketch": "pencil.and.scribble", "Lyrics": "music.note", "Speed Test": "gauge.with.dots.needle.67percent",
                          "Mac Check": "stethoscope", "Screenshots": "camera.viewfinder"]
}

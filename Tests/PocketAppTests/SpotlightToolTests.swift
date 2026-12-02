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

    func testSwitchesFlipInPlaceAndToolsCloseTheMenu() {
        let model = launcher()
        var closed = 0, opened = 0
        model.close = { closed += 1 }
        model.tools[0].action = { opened += 1 }
        let cleanIndex = model.items.firstIndex { $0.title == "Clean Copied Text" }!
        model.switches[cleanIndex - model.tools.count] = LauncherModel.Item(symbol: "textformat", title: "Clean Copied Text", isToggle: true) {
            model.cleanTextOn.toggle()
        }
        let size = SpotlightRendering.size(LauncherView(model: model))

        model.selection = cleanIndex
        XCTAssertTrue(model.handle(.enter))
        XCTAssertTrue(model.cleanTextOn, "↩ flips it on")
        XCTAssertEqual(closed, 0, "and the menu stays open")
        model.run(model.items[cleanIndex])
        XCTAssertFalse(model.cleanTextOn, "a click flips it back")
        XCTAssertEqual(closed, 0)
        XCTAssertEqual(SpotlightRendering.size(LauncherView(model: model)), size, "nothing moves")

        XCTAssertTrue(model.handle(.command("1")))
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(closed, 1, "opening a tool closes the menu")
    }

    private func type(_ text: String, into model: LauncherModel) {
        for character in text { XCTAssertTrue(model.handle(.typed(String(character)))) }
    }

    func testTypingFindsAToolByNameOrByWhatItsFor() {
        let model = launcher()
        model.tools.append(LauncherModel.Item(symbol: "circle", title: "Compress") {})
        model.tools.append(LauncherModel.Item(symbol: "circle", title: "Time Zones") {})
        model.tools.append(LauncherModel.Item(symbol: "circle", title: "Color Picker") {})

        type("zip", into: model)
        XCTAssertEqual(model.shown.map(\.title), ["Compress"], "an everyday word finds the tool")
        model.query = ""
        type("clock", into: model)
        XCTAssertEqual(model.shown.map(\.title), ["Time Zones"])
        model.query = ""
        type("colour", into: model)
        XCTAssertEqual(model.shown.first?.title, "Color Picker", "British spelling too")
        model.query = ""
        type("c", into: model)
        XCTAssertEqual(model.shownTools.map(\.title), ["Convert", "Compress", "Color Picker", "Mac Check"],
                       "names starting with what's typed come first, in menu order, then names with a word that does")
        XCTAssertEqual(model.shownSwitches.map(\.title), ["Clean Copied Text"], "switches stay below the tools")
        model.query = ""
        type("ack", into: model)
        XCTAssertEqual(model.shown.map(\.title), ["Blackout"], "from three letters, anywhere in a name")
        model.query = ""
        type("check", into: model)
        XCTAssertEqual(model.shown.first?.title, "Mac Check", "any word of a name counts")
    }

    func testSearchKeys() {
        let model = launcher()
        var opened = 0, closed = 0
        model.close = { closed += 1 }
        model.tools[model.tools.firstIndex { $0.title == "Speed Test" }!].action = { opened += 1 }

        XCTAssertTrue(model.handle(.typed(" ")), "a leading space is swallowed")
        XCTAssertEqual(model.query, "")
        model.selection = 3
        type("wifi", into: model)
        XCTAssertEqual(model.selection, 0, "typing selects the best match")
        XCTAssertEqual(model.shown.map(\.title), ["Speed Test"])
        XCTAssertTrue(model.handle(.down))
        XCTAssertEqual(model.selection, 0, "the arrows stay within the matches")
        XCTAssertTrue(model.handle(.backspace))
        XCTAssertEqual(model.query, "wif")
        XCTAssertTrue(model.handle(.enter))
        XCTAssertEqual(opened, 1, "↩ opens the match")
        XCTAssertEqual(closed, 1)

        type("zzz", into: model)
        XCTAssertTrue(model.shown.isEmpty)
        XCTAssertFalse(model.handle(.enter), "nothing to open")
        XCTAssertTrue(model.handle(.escape), "Esc clears the search first")
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(model.shown.count, model.items.count)
        XCTAssertFalse(model.handle(.escape), "then closes the menu")
        XCTAssertTrue(model.handle(.backspace), "Delete with nothing typed does nothing harmful")

        type(String(repeating: "a", count: 40), into: model)
        XCTAssertEqual(model.query.count, LauncherModel.longestQuery, "the search stops growing")
        model.refresh(cleanText: false, lyrics: false)
        XCTAssertEqual(model.query, "", "reopening the menu starts without a search")
    }

    func testCommandNumbersKeepTheirToolWhileSearching() {
        let model = launcher()
        var opened: [String] = []
        for index in model.tools.indices {
            let title = model.tools[index].title
            model.tools[index].action = { opened.append(title) }
        }
        type("sketch", into: model)
        XCTAssertTrue(model.handle(.command("1")))
        XCTAssertEqual(opened, ["Download"], "⌘1 is still the first tool")
    }

    func testSearchingKeepsTheMenuWidth() {
        let model = launcher()
        let width = SpotlightRendering.size(LauncherView(model: model)).width
        model.query = "pdf"
        XCTAssertEqual(SpotlightRendering.size(LauncherView(model: model)).width, width)
        model.query = "speed"
        XCTAssertEqual(SpotlightRendering.size(LauncherView(model: model)).width, width)
    }

    // MARK: Convert

    func testConvertSuggestsFormats() {
        let model = ConvertModel()
        XCTAssertTrue(model.suggestions.isEmpty, "nothing to offer before a file is chosen")
        // A video: every video format it can become, then its sound in every audio format, under "Audio".
        model.file = URL(fileURLWithPath: "/tmp/Holiday clip.mp4")
        XCTAssertEqual(model.suggestions, ["mov", "m4v", "mkv", "webm", "gif", "avi", "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus"])
        XCTAssertEqual(model.items.first { $0.section != nil }?.id, "mp3")
        XCTAssertEqual(model.items.compactMap(\.section), ["Audio"])
        model.file = URL(fileURLWithPath: "/tmp/Holiday clip.mov")
        XCTAssertEqual(Array(model.suggestions.prefix(3)), ["mp4", "m4v", "mkv"], "most useful first, never itself")
        model.format = "m"
        XCTAssertEqual(model.suggestions.first, "mp4")
        XCTAssertTrue(model.suggestions.allSatisfy { $0.contains("m") })
        XCTAssertTrue(model.items.allSatisfy { $0.section == nil }, "no heading while typing")
        model.format = "g"
        XCTAssertEqual(model.suggestions.first, "gif")
        XCTAssertFalse(model.suggestions.contains("jpg"), "typing searches only what a video can become")
        XCTAssertFalse(model.suggestions.contains("png"))
        model.format = ".GIF"
        XCTAssertEqual(model.suggestions.first, "gif")
        model.format = "xyz"
        XCTAssertEqual(model.suggestions, [], "nothing a video can't become")
        model.format = ""
        model.file = URL(fileURLWithPath: "/tmp/photo.heic")
        XCTAssertEqual(model.suggestions, ["png", "jpg", "pdf", "tiff", "avif", "gif", "bmp", "ico"])
        model.file = URL(fileURLWithPath: "/tmp/voice memo.m4a")
        XCTAssertEqual(model.suggestions, ["mp3", "wav", "flac", "aac", "ogg", "opus"])
        model.file = URL(fileURLWithPath: "/tmp/photo.png")
        model.format = "pn"
        XCTAssertFalse(model.suggestions.contains("png"), "not the format it already is")
        // Only the web converter knows documents: there, something typed is offered as it is.
        model.file = URL(fileURLWithPath: "/tmp/notes.docx")
        model.format = "xyz"
        XCTAssertEqual(model.suggestions, ["xyz"])
        // Everything offered for media and pictures is something the native converter really produces
        // (each pair is converted for real in ConversionMatrixTests).
        for ext in ["mp4", "mov", "m4v", "mkv", "webm", "avi", "gif", "mp3", "wav", "png", "jpg", "heic", "pdf"] {
            model.file = URL(fileURLWithPath: "/tmp/x.\(ext)")
            model.format = ""
            XCTAssertEqual(model.suggestions, NativeConverter.targets(forExtension: ext), ext)
        }
    }

    // MARK: Speed Test

    static let speed = SpeedTest.Result(date: Date(), mode: .parallel, downloadMbps: 239.02, uploadMbps: 59.88, responsivenessRPM: 479,
                                        rating: "Medium", idleLatencyMs: 31.4, interfaceType: "wifi", interfaceName: "en0",
                                        server: "edge.aaplimg.com", bytesTransferred: 312_700_000)

    func testSpeedTestOpensFreshAndKeepsARunningTest() {
        let model = SpeedTestModel(toolAvailable: true, history: [Self.speed])
        XCTAssertNil(model.result, "never shows the previous result")
        model.preview(result: Self.speed)
        model.prepareForOpen()
        XCTAssertNil(model.result, "every opening starts fresh")
        model.preview(progress: SpeedTest.Progress(downloadMbps: 50, uploadMbps: 10, responsivenessRPM: 300))
        model.prepareForOpen()
        XCTAssertTrue(model.running, "a running test carries on")
        XCTAssertEqual(model.download, 50)
    }

    // MARK: Sizes

    func testEveryToolIsSpotlightWidth() {
        let speed = SpeedTestModel(toolAvailable: true, history: [Self.speed])
        speed.preview(result: Self.speed)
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
        // Switching Clean Copied Text or moving the selection never changes the menu's size or layout.
        let menuModel = launcher()
        let off = SpotlightRendering.size(LauncherView(model: menuModel))
        menuModel.cleanTextOn = true
        XCTAssertEqual(SpotlightRendering.size(LauncherView(model: menuModel)), off)
        menuModel.selection = 9
        XCTAssertEqual(SpotlightRendering.size(LauncherView(model: menuModel)), off)
        XCTAssertEqual(menuModel.items.count, 11)
        // The menu is menu-sized: as wide as its longest row needs, about 26pt a row.
        let menu = SpotlightRendering.size(LauncherView(model: launcher()))
        XCTAssertGreaterThanOrEqual(menu.width, MenuMetrics.minimumWidth)
        XCTAssertLessThanOrEqual(menu.width, 240)
        XCTAssertEqual(menu.height, 11 * MenuMetrics.rowHeight + 9 + 2 * MenuMetrics.inset, accuracy: 0.5)
    }

    // MARK: Renders

    func testDesignRenders() throws {
        guard ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] != nil else { return }

        let launcher = launcher()
        launcher.cleanTextOn = true
        let searching = self.launcher()
        searching.tools.append(LauncherModel.Item(symbol: "arrow.down.right.and.arrow.up.left", title: "Compress") {})
        searching.query = "zip"
        let nothing = self.launcher()
        nothing.query = "qqq"
        try SpotlightRendering.renderTool("Menu bar", states: [
            ("1 menu", true, AnyView(LauncherView(model: launcher))),
            ("2 searching", false, AnyView(LauncherView(model: searching))),
            ("3 no match", false, AnyView(LauncherView(model: nothing))),
        ], canvas: CGSize(width: 960, height: 520), top: 20)

        let empty = ConvertModel()
        let chosen = ConvertModel()
        chosen.file = URL(fileURLWithPath: "/tmp/Holiday clip.mp4")
        let typed = ConvertModel()
        typed.file = URL(fileURLWithPath: "/tmp/Holiday clip.mov")
        typed.format = "w"
        try SpotlightRendering.renderTool("Convert", states: [
            ("1 choose a file", false, AnyView(ConvertView(model: empty))),
            ("2 file chosen", true, AnyView(ConvertView(model: chosen))),
            ("3 typing a format", false, AnyView(ConvertView(model: typed))),
        ], readme: ["3 typing a format": "convert"])

        let ready = SpeedTestModel(toolAvailable: true, history: [])
        let running = SpeedTestModel(toolAvailable: true, history: [])
        running.preview(progress: SpeedTest.Progress(downloadMbps: 96.4, uploadMbps: 31.2, responsivenessRPM: 540))
        let result = SpeedTestModel(toolAvailable: true, history: [Self.speed])
        result.preview(result: Self.speed)
        try SpotlightRendering.renderTool("Speed Test", states: [
            ("1 ready", false, AnyView(SpeedTestView(model: ready))),
            ("2 testing", false, AnyView(SpeedTestView(model: running))),
            ("3 result", true, AnyView(SpeedTestView(model: result))),
        ], readme: ["3 result": "speed-test"])

        let state = KeyboardLockState()
        state.remaining = 87
        try SpotlightRendering.renderTool("Lock Keyboard", states: [("1 locked", true, AnyView(KeyboardLockView(state: state, unlock: {})))],
                                          readme: ["1 locked": "lock-keyboard"])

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
        // The real window's frame and toolbar around a drawn page (the page view itself is AppKit, which
        // can't be drawn offscreen).
        let page = VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Color.white
                VStack(alignment: .leading, spacing: 12) {
                    Text("Invoice 2026-114").font(.system(size: 24, weight: .bold))
                    Text("Bill to").foregroundStyle(.gray)
                    Rectangle().fill(.black).frame(width: 260, height: 18)
                    Text("Garden supplies, 3 items")
                    Text("Seeds, compost and a watering can")
                    Spacer().frame(height: 8)
                    Text("Total due 128.40").font(.system(size: 15, weight: .semibold))
                }
                .font(.system(size: 14))
                .foregroundStyle(.black)
                .padding(40)
            }
            .frame(width: 440, height: 480)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding([.horizontal, .top], BlackoutView.margin)
            BlackoutToolbar(model: loaded).frame(height: BlackoutView.toolbarHeight)
        }
        .spotlightSurface(cornerRadius: Spot.panelRadius, depth: .tight)
        try SpotlightRendering.renderTool("Blackout", states: [
            ("1 choose", true, AnyView(BlackoutChooserView(model: chooser))),
            ("2 document open", true, AnyView(page)),
        ], canvas: CGSize(width: 960, height: 760), readme: ["2 document open": "blackout"])
    }
}

enum LauncherTests {
    static let symbols = ["Download": "arrow.down.circle", "Blackout": "eye.slash", "Convert": "arrow.triangle.2.circlepath",
                          "Sketch": "pencil.and.scribble", "Lyrics": "music.note", "Speed Test": "gauge.with.dots.needle.67percent",
                          "Mac Check": "stethoscope", "Screenshots": "camera.viewfinder"]
}

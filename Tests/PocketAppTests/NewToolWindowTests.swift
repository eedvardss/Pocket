import PocketCore
import SwiftUI
import XCTest
@testable import Pocket

@MainActor
final class NewToolWindowTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "pocket-tests-\(UUID().uuidString)")! }

    func testTimeZoneRows() {
        let model = TimeZoneModel(defaults: defaults())
        XCTAssertEqual(model.items.count, 4)
        XCTAssertEqual(model.items.first?.section, "Now")
        model.text = "3pm tokyo"
        XCTAssertTrue(model.items.first?.section?.contains("in Tokyo") ?? false)
        model.text = "lisb"
        XCTAssertEqual(model.items.first?.title, "Add Lisbon")
        model.items.first?.action?()
        XCTAssertEqual(model.items.count, 5)
        XCTAssertEqual(TimeZoneModel(defaults: model.defaultsForTests).items.count, 5, "kept")
        // A time with a place Pocket doesn't know says so and offers places.
        model.text = "3pm tokio"
        XCTAssertEqual(model.items.first?.id, "unknown")
        XCTAssertTrue(model.items.contains { $0.title == "Tokyo" })
        // Your own city isn't listed twice among the starters.
        XCTAssertEqual(Set(TimeZoneModel.starters.map(\.zone)).count, TimeZoneModel.starters.count)
    }

    func testColorPickerRows() {
        let history = ColorHistory(defaults: defaults())
        let watcher = CopiedColorWatcher(history: history, pasteboard: NSPasteboard(name: NSPasteboard.Name("t-\(UUID())")))
        history.add(ColorEntry(color: ColorValue(r: 1, g: 0.2, b: 0.4), code: "#FF3366", copied: false))
        history.add(ColorEntry(color: ColorValue(r: 0.04, g: 0.52, b: 1), code: "rgb(10, 132, 255)", copied: true))
        let model = ColorPickerModel(history: history, watcher: watcher)
        let ids = model.items.map(\.id)
        XCTAssertEqual(ids.first, "pick")
        XCTAssertTrue(ids.contains("format-OKLCH"))
        XCTAssertTrue(model.items.contains { $0.section == "Picked" })
        model.typed("hsl(210, 100%, 50%)")
        XCTAssertEqual(model.color.hex, "#007FFF")
    }

    func testDesign() throws {
        let zones = TimeZoneModel(defaults: defaults())
        let converting = TimeZoneModel(defaults: defaults())
        converting.text = "tomorrow 9am new york"
        let history = ColorHistory(defaults: defaults())
        for (index, code) in ["#FF3366", "#34C759", "#AF52DE"].enumerated() {
            history.add(ColorEntry(color: ColorValue.parse(code)!, code: code, date: Date().addingTimeInterval(Double(-index * 600)), copied: false))
        }
        for code in ["rgb(10, 132, 255)", "hsl(48, 100%, 50%)", "oklch(62% 0.2 25)"] {
            history.add(ColorEntry(color: ColorValue.parse(code)!, code: code, date: Date().addingTimeInterval(-7200), copied: true))
        }
        let colors = ColorPickerModel(history: history, watcher: CopiedColorWatcher(history: history, pasteboard: NSPasteboard(name: .init("d-\(UUID())"))))
        colors.show(ColorValue.parse("#FF3366")!)
        let background = RemoveBackgroundModel()
        if let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: "/Library/User Pictures/Animals/Parrot.heic") as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let result = try? BackgroundRemover.remove(from: image) {
            background.preview(name: "Parrot", original: image, result: result)
        }
        try SpotlightRendering.renderTool("New tools", states: [
            ("1 time zones", false, AnyView(TimeZoneView(model: zones))),
            ("2 converting", false, AnyView(TimeZoneView(model: converting))),
            ("3 colors", true, AnyView(ColorPickerView(model: colors, history: history))),
            ("4 remove background", false, AnyView(RemoveBackgroundView(model: background))),
            ("5 pdf start", false, AnyView(PDFChooserView(model: PDFChooserModel()))),
        ], canvas: CGSize(width: 960, height: 900),
           readme: ["3 colors": "color-picker", "4 remove background": "remove-background"])
    }
}

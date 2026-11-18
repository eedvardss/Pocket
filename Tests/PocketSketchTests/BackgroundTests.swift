import AppKit
import ImageIO
import XCTest
@testable import PocketSketch

@MainActor
final class BackgroundTests: XCTestCase {
    func testThemeFollowsThePageBackground() {
        var page = SketchPage(name: "P")
        XCTAssertFalse(SketchTheme.forPage(page, systemDark: false).isDark)
        XCTAssertTrue(SketchTheme.forPage(page, systemDark: true).isDark, "no background: follows the system")

        page.background = "#1F3A2E"
        XCTAssertTrue(SketchTheme.forPage(page, systemDark: false).isDark, "a dark page gets light ink even in light mode")
        page.background = "#FBF5E6"
        XCTAssertFalse(SketchTheme.forPage(page, systemDark: true).isDark, "a light page gets dark ink even in dark mode")

        // Every preset keeps black-or-white ink readable (WCAG contrast ≥ 7:1).
        for preset in SketchTheme.backgroundPresets {
            let value = SketchTheme.parseHex(preset.hex)!
            let theme = SketchTheme.forPage(SketchPage(name: "P", shapes: []).with(background: preset.hex), systemDark: false)
            let ink = SketchTheme.luminance(theme.isDark ? 0xF2F2F2 : 0x1D1D1D)
            let bg = SketchTheme.luminance(value)
            let contrast = (max(ink, bg) + 0.05) / (min(ink, bg) + 0.05)
            XCTAssertGreaterThan(contrast, 7, "\(preset.name)")
        }
    }

    func testSetBackgroundIsUndoableAndValidated() {
        let editor = SketchEditor()
        editor.setBackground("#fbf5e6")
        XCTAssertEqual(editor.page.background, "#FBF5E6")
        editor.setBackground("not a colour")
        XCTAssertEqual(editor.page.background, "#FBF5E6", "invalid input is ignored")
        editor.undoManager.undo()
        XCTAssertNil(editor.page.background)
        editor.undoManager.redo()
        XCTAssertEqual(editor.page.background, "#FBF5E6")
        editor.setBackground(nil)
        XCTAssertNil(editor.page.background)
    }

    func testExportsUseThePageBackground() throws {
        var shape = Shape(id: "r", kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        shape.style.dash = .solid
        var page = SketchPage(name: "P", shapes: [shape])
        page.background = "#1F3A2E"
        let renderer = SketchRenderer(theme: SketchTheme.forPage(page, systemDark: false))
        let png = try XCTUnwrap(SketchExport.png(page.shapes, renderer: renderer, scale: 1))
        let image = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        // Raw sRGB bytes of the top-left pixel (no colour conversion).
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(Int(bytes[0]), 0x1F, accuracy: 1)
        XCTAssertEqual(Int(bytes[1]), 0x3A, accuracy: 1)
        XCTAssertEqual(Int(bytes[2]), 0x2E, accuracy: 1)
        XCTAssertTrue(SketchExport.svg(page.shapes, renderer: renderer, transparent: false).contains("fill=\"#1f3a2e\""))
    }

    func testCanvasChromeMatchesADarkPage() {
        let editor = SketchEditor()
        let canvas = SketchCanvasView(editor: editor, store: SketchStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("pocket-bg")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        editor.setBackground("#000000")
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertTrue(canvas.renderer.theme.isDark)
        editor.setBackground(nil)
        XCTAssertNil(window.appearance, "automatic follows the system again")
    }
}

private extension SketchPage {
    func with(background: String) -> SketchPage {
        var copy = self
        copy.background = background
        return copy
    }
}

import AppKit
import SwiftUI
import XCTest
@testable import PocketSketch

/// Sketch's floating chrome in Pocket's glass, over a real drawing, rendered offscreen with ImageRenderer
/// (no window is created). The style panel is left out: its sliders and segmented pickers are AppKit
/// controls, which ImageRenderer can't draw. Runs with POCKET_DESIGN_OUT; writes to its Sketch folder.
@MainActor
final class ChromeRenders: XCTestCase {
    /// The README's picture: a small hand-drawn plan in a Sketch window, written to POCKET_README_CAPTURES/sketch.png
    /// (a 2x window with rounded corners and no shadow, as `screencapture -o` would give).
    func testReadmeWindow() throws {
        guard let root = ProcessInfo.processInfo.environment["POCKET_README_CAPTURES"] else { return }
        let actions = SketchActions(export: { _ in }, insertImage: {}, copyPNG: {}, viewSize: { .zero })
        let editor = SketchEditor()
        editor.add(ReadmePlan.shapes(), select: false)
        editor.tool = .draw
        let drawing = try XCTUnwrap(SketchExport.png(editor.shapes, renderer: SketchRenderer(theme: .dark), scale: 2))
        let picture = try XCTUnwrap(NSImage(data: drawing))
        let size = CGSize(width: 1100, height: 720)
        let window = ZStack {
            // The canvas is the drawing's own background, so the drawing doesn't sit on a card.
            Color(cgColor: SketchTheme.dark.background)
            Image(nsImage: picture).resizable().scaledToFit().padding(.horizontal, 70).padding(.top, 70).padding(.bottom, 90)
            VStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    HStack(spacing: 8) {
                        ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                                 Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { Circle().fill($0).frame(width: 12, height: 12) }
                    }
                    .padding(.leading, 20)
                    TopBar(editor: editor, chrome: SketchChromeState(), actions: actions)
                        .padding(.leading, SketchChrome.trafficLightsWidth)
                        .padding(.trailing, 10)
                }
                .frame(height: SketchChrome.titleBarHeight)
                Spacer(minLength: 0)
                ToolBar(editor: editor, actions: actions).padding(.bottom, 14)
            }
            .padding(.top, 6)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: window)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: root).appendingPathComponent("sketch.png"))
    }

    func testDesignRenders() throws {
        guard let root = ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] else { return }
        let folder = URL(fileURLWithPath: root).appendingPathComponent("Sketch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let actions = SketchActions(export: { _ in }, insertImage: {}, copyPNG: {}, viewSize: { .zero })
        var written: [URL] = []
        for theme in [SketchTheme.dark, .light] {
            let editor = SketchEditor()
            editor.add(RenderTests.showcase(), select: false)
            editor.tool = .rectangle
            let drawing = try XCTUnwrap(SketchExport.png(editor.shapes, renderer: SketchRenderer(theme: theme), scale: 1))
            let picture = try XCTUnwrap(NSImage(data: drawing))
            let canvas = ZStack {
                Color(nsColor: theme.isDark ? NSColor(white: 0.12, alpha: 1) : .white)
                Image(nsImage: picture).resizable().scaledToFit().padding(90)
                VStack(spacing: 8) {
                    TopBar(editor: editor, chrome: SketchChromeState(), actions: actions)
                        .padding(.leading, SketchChrome.trafficLightsWidth)
                        .padding(.trailing, 10)
                        .frame(height: SketchChrome.titleBarHeight)
                    Spacer(minLength: 0)
                    ToolBar(editor: editor, actions: actions).padding(.bottom, 14)
                }
                .padding(.top, 6)
            }
            .frame(width: 1000, height: 700)
            .environment(\.colorScheme, theme.isDark ? .dark : .light)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let url = folder.appendingPathComponent(theme.isDark ? "1 drawing, dark.png" : "1 drawing, light.png")
            try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
            written.append(url)
        }
        // Overview: both side by side at half size.
        let reps = try written.map { try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: $0))) }
        let width = reps.reduce(0) { $0 + $1.pixelsWide / 2 } + 48 * 3, height = reps[0].pixelsHigh / 2 + 160
        let sheet = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
        NSColor(white: 0.06, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        ("Sketch" as NSString).draw(at: NSPoint(x: 48, y: height - 80),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 44, weight: .bold), .foregroundColor: NSColor.white])
        var x = 48
        for rep in reps {
            rep.draw(in: NSRect(x: x, y: 48, width: rep.pixelsWide / 2, height: rep.pixelsHigh / 2))
            x += rep.pixelsWide / 2 + 48
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(sheet.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("Overview.png"))
        XCTAssertTrue(NSApp?.windows.filter(\.isVisible).isEmpty ?? true, "nothing may appear on screen")
    }
}

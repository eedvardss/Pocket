import AppKit
import SwiftUI
import XCTest
@testable import PocketSketch

/// Guards against controls overflowing their panels: each piece of Sketch's chrome is
/// measured at its natural size and compared with the space it's given. Set
/// POCKET_RENDER_OUT to also write snapshots for a visual check.
@MainActor
final class ChromeLayoutTests: XCTestCase {
    /// The Sketch window's minimum content width.
    static let minimumWindowWidth: CGFloat = SketchChrome.minimumSize.width

    /// The size the view takes when offered `width`. Anything that can't shrink to fit
    /// (wrapping text can; segmented controls and fixed frames can't) makes it wider.
    private func fittingSize<V: View>(_ view: V, width: CGFloat = 10_000) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 100_000))
    }

    private func snapshot<V: View>(_ view: V, size: CGSize, name: String, dark: Bool = false) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_RENDER_OUT"] else { return }
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    private func editor(selecting kinds: [ShapeKind]? = nil, tool: SketchTool) -> SketchEditor {
        let editor = SketchEditor()
        editor.add(RenderTests.showcase(), select: false)
        editor.tool = tool
        if let kinds {
            editor.setSelection(editor.shapes.filter { kinds.contains($0.kind) }.map(\.id))
        }
        return editor
    }

    func testStylePanelFitsInEveryState() {
        var cases: [(String, SketchEditor)] = SketchTool.allCases
            .filter { $0 != .select && $0 != .hand }
            .map { ($0.rawValue, editor(tool: $0)) }
        cases.append(("select-all", editor(selecting: ShapeKind.allCases, tool: .select)))
        cases.append(("select-arrows", editor(selecting: [.arrow], tool: .select)))
        cases.append(("select-text", editor(selecting: [.text], tool: .select)))

        for (name, editor) in cases {
            let size = fittingSize(StylePanelSections(editor: editor), width: StylePanel.width)
            XCTAssertLessThanOrEqual(size.width, StylePanel.width, "style panel overflows for \(name): \(size.width)pt")
            snapshot(StylePanel(editor: editor), size: CGSize(width: StylePanel.width + 20, height: min(900, size.height + 20)), name: "style-\(name)")
        }
    }

    func testToolBarFitsTheNarrowestWindow() {
        let actions = SketchActions(export: { _ in }, insertImage: {}, copyPNG: {}, viewSize: { .zero })
        let available = Self.minimumWindowWidth - 24
        let width = fittingSize(ToolBar(editor: SketchEditor(), actions: actions), width: available).width
        XCTAssertLessThanOrEqual(width, available, "tool bar needs \(width)pt")
    }

    func testTopBarFitsTheNarrowestWindow() {
        let actions = SketchActions(export: { _ in }, insertImage: {}, copyPNG: {}, viewSize: { .zero })
        let editor = SketchEditor()
        editor.renamePage(editor.page.id, to: "A very long page name that would push the buttons off the edge")
        // The top bar sits after the traffic lights with a 10pt margin.
        let available = Self.minimumWindowWidth - SketchChrome.trafficLightsWidth - 10
        let top = fittingSize(TopBar(editor: editor, chrome: SketchChromeState(), actions: actions), width: available).width
        XCTAssertLessThanOrEqual(top, available, "top bar needs \(top)pt")
        let height = fittingSize(TopBar(editor: editor, chrome: SketchChromeState(), actions: actions), width: available).height
        XCTAssertLessThanOrEqual(height, SketchChrome.titleBarHeight, "top bar is taller than the title bar row")

        let chrome = SketchChromeState()
        chrome.showingFind = true
        let find = fittingSize(FindBar(editor: editor, chrome: chrome, actions: actions), width: 300).width
        XCTAssertLessThanOrEqual(find + StylePanel.width + 22, Self.minimumWindowWidth, "find bar needs \(find)pt")
    }

    func testWholeChromeSnapshots() {
        let actions = SketchActions(export: { _ in }, insertImage: {}, copyPNG: {}, viewSize: { .zero })
        for dark in [false, true] {
            let editor = editor(selecting: [.arrow], tool: .select)
            let canvas = SketchCanvasView(editor: editor, store: SketchStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("pocket-chrome")))
            let chrome = SketchChromeState()
            chrome.showingFind = true
            snapshot(SketchChrome(editor: editor, chrome: chrome, canvas: canvas, actions: actions),
                     size: CGSize(width: Self.minimumWindowWidth, height: 420), name: "chrome-minimum-\(dark ? "dark" : "light")", dark: dark)
        }
    }
}

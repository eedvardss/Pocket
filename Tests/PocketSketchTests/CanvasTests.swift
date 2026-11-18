import AppKit
import XCTest
@testable import PocketSketch

/// Drives the real canvas view with synthesized mouse, keyboard and scroll events.
@MainActor
final class CanvasTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SketchCanvasView!
    private var editor: SketchEditor!
    private var folder: URL!
    private let height: CGFloat = 600

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-canvas-\(UUID().uuidString)")
        editor = SketchEditor()
        canvas = SketchCanvasView(editor: editor, store: SketchStore(folder: folder))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        window.makeFirstResponder(canvas)
    }

    override func tearDown() async throws {
        window.close()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Event helpers (points are in the canvas's flipped coordinates)

    private func mouse(_ type: NSEvent.EventType, _ p: CGPoint, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: height - p.y), modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    private func drag(from a: CGPoint, to b: CGPoint, steps: Int = 10, flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, a, flags: flags))
        for i in 1...steps {
            canvas.mouseDragged(with: mouse(.leftMouseDragged, a.lerp(to: b, CGFloat(i) / CGFloat(steps)), flags: flags))
        }
        canvas.mouseUp(with: mouse(.leftMouseUp, b, flags: flags))
    }

    private func click(_ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, p, flags: flags, clicks: clicks))
        canvas.mouseUp(with: mouse(.leftMouseUp, p, flags: flags, clicks: clicks))
    }

    private func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    // MARK: Tests

    func testPenStrokeBecomesAShape() {
        editor.tool = .draw
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 180), steps: 30)
        XCTAssertEqual(editor.shapes.count, 1)
        XCTAssertEqual(editor.shapes.first?.kind, .draw)
        XCTAssertEqual(editor.tool, .draw, "the pen stays selected")
        XCTAssertGreaterThan(editor.shapes[0].points?.count ?? 0, 20)
    }

    func testShortcutCreatesARectangleThenReturnsToSelect() {
        canvas.keyDown(with: key("r"))
        XCTAssertEqual(editor.tool, .rectangle)
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 260, y: 220))
        XCTAssertEqual(editor.shapes.first?.kind, .rectangle)
        XCTAssertEqual(editor.shapes.first?.frame, CGRect(x: 100, y: 100, width: 160, height: 120))
        XCTAssertEqual(editor.tool, .select)
        XCTAssertEqual(editor.selection, [editor.shapes[0].id])
    }

    func testClickSelectsAndDragMovesWithOneUndo() {
        editor.add([Shape(id: "r", kind: .rectangle, frame: CGRect(x: 100, y: 100, width: 100, height: 100))], select: false)
        // Undo groups everything in one run-loop pass; real events arrive in separate passes.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        editor.tool = .select
        click(CGPoint(x: 100, y: 150))   // on the edge of a hollow rectangle
        XCTAssertEqual(editor.selection, ["r"])
        drag(from: CGPoint(x: 100, y: 150), to: CGPoint(x: 160, y: 190))
        XCTAssertEqual(editor.shape("r")?.x ?? 0, 160, accuracy: 0.001)
        editor.undoManager.undo()
        XCTAssertEqual(editor.shape("r")?.x, 100)
    }

    func testMarqueeSelects() {
        editor.add([Shape(id: "a", kind: .ellipse, frame: CGRect(x: 100, y: 100, width: 40, height: 40)),
                    Shape(id: "b", kind: .ellipse, frame: CGRect(x: 400, y: 400, width: 40, height: 40))], select: false)
        editor.tool = .select
        drag(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 200, y: 200))
        XCTAssertEqual(editor.selection, ["a"])
    }

    func testDoubleClickCreatesTextAndTypingCommitsIt() throws {
        editor.tool = .select
        click(CGPoint(x: 300, y: 300), clicks: 2)
        let textView = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        textView.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        canvas.finishTextEditing()
        let text = try XCTUnwrap(editor.shapes.first)
        XCTAssertEqual(text.kind, .text)
        XCTAssertEqual(text.text, "Hello")
        XCTAssertTrue(canvas.subviews.isEmpty, "the editor closes")
    }

    func testDeleteKeyAndNudge() {
        editor.add([Shape(id: "r", kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 10, height: 10))])
        canvas.keyDown(with: key(String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124, flags: .shift))
        XCTAssertEqual(editor.shape("r")?.x, 10)
        canvas.keyDown(with: key("\u{7f}", code: 51))
        XCTAssertTrue(editor.shapes.isEmpty)
    }

    func testTrackpadScrollPansAndCommandScrollZooms() throws {
        let before = editor.camera
        let pan = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -30, wheel2: -40, wheel3: 0))
        pan.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: pan)))
        XCTAssertNotEqual(editor.camera.x, before.x)
        XCTAssertEqual(editor.camera.zoom, before.zoom)

        let zoom = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: zoom)))
        XCTAssertNotEqual(editor.camera.zoom, before.zoom, "a mouse wheel zooms")
    }

    func testArrowToolBindsBetweenShapes() {
        editor.add([Shape(id: "a", kind: .rectangle, frame: CGRect(x: 50, y: 50, width: 100, height: 100)),
                    Shape(id: "b", kind: .rectangle, frame: CGRect(x: 400, y: 50, width: 100, height: 100))], select: false)
        editor.tool = .arrow
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 450, y: 100))
        let arrow = editor.shapes.first { $0.kind == .arrow }
        XCTAssertEqual(arrow?.startBinding?.shapeID, "a")
        XCTAssertEqual(arrow?.endBinding?.shapeID, "b")
    }

    func testEscapeCancelsADrag() {
        editor.add([Shape(id: "r", kind: .rectangle, frame: CGRect(x: 100, y: 100, width: 100, height: 100))], select: false)
        editor.tool = .select
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 100, y: 150)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 200, y: 250)))
        canvas.keyDown(with: key("\u{1b}", code: 53))
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 200, y: 250)))
        XCTAssertEqual(editor.shape("r")?.x, 100)
    }

    func testCanvasDrawsWithoutErrors() throws {
        editor.add(RenderTests.showcase(), select: false)
        editor.showGrid = true
        editor.setSelection(["box1"])
        let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        XCTAssertGreaterThan(rep.pixelsWide, 0)
    }
}

import AppKit
import XCTest
@testable import PocketPhoto

/// Drives the real canvas with synthesized mouse and key events.
@MainActor
final class PhotoCanvasTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: PhotoCanvasView!
    private var editor: PhotoEditor!
    private let height: CGFloat = 600

    override func setUp() async throws {
        // A 400 × 300 photo shown at 100%, its top-left corner at (100, 100) in the view.
        let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        editor = PhotoEditor(source: try PhotoSource(data: png, name: "grey"))
        editor.viewInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        canvas = PhotoCanvasView(editor: editor)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        window.makeFirstResponder(canvas)
        editor.setZoom(1)
        editor.panBy(100 - editor.pan.x, 100 - editor.pan.y)
    }

    override func tearDown() async throws {
        window.close()
    }

    private func mouse(_ type: NSEvent.EventType, _ p: CGPoint, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: height - p.y), modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    /// From and to are in photo pixels.
    private func drag(_ a: CGPoint, _ b: CGPoint, steps: Int = 8, flags: NSEvent.ModifierFlags = []) {
        let a = CGPoint(x: a.x + 100, y: a.y + 100), b = CGPoint(x: b.x + 100, y: b.y + 100)
        canvas.mouseDown(with: mouse(.leftMouseDown, a, flags: flags))
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), flags: flags))
        }
        canvas.mouseUp(with: mouse(.leftMouseUp, b, flags: flags))
    }

    private func click(_ p: CGPoint, clicks: Int = 1) {
        let p = CGPoint(x: p.x + 100, y: p.y + 100)
        canvas.mouseDown(with: mouse(.leftMouseDown, p, clicks: clicks))
        canvas.mouseUp(with: mouse(.leftMouseUp, p, clicks: clicks))
    }

    private func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                              isARepeat: false, keyCode: code)!)
    }

    func testDrawingARectangleThenMovingAndResizingIt() throws {
        editor.tool = .rectangle
        drag(CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 100))
        let layer = try XCTUnwrap(editor.selectedLayer)
        XCTAssertEqual(layer.kind, .rectangle)
        XCTAssertEqual(layer.frame, CGRect(x: 50, y: 50, width: 100, height: 50))
        XCTAssertEqual(editor.tool, .select, "back to selecting after a shape")
        XCTAssertEqual(editor.document.layers.count, 1)

        drag(CGPoint(x: 100, y: 75), CGPoint(x: 130, y: 95))
        XCTAssertEqual(editor.selectedLayer?.frame, CGRect(x: 80, y: 70, width: 100, height: 50))
        drag(CGPoint(x: 180, y: 120), CGPoint(x: 230, y: 140))
        XCTAssertEqual(editor.selectedLayer?.frame, CGRect(x: 80, y: 70, width: 150, height: 70))

        // Each gesture is one undo step.
        editor.undo()
        XCTAssertEqual(editor.selectedLayer?.frame, CGRect(x: 80, y: 70, width: 100, height: 50))
        editor.undo()
        editor.undo()
        XCTAssertTrue(editor.document.layers.isEmpty)
    }

    func testClickingWithAShapeToolMakesOneOfTheUsualSize() {
        editor.tool = .ellipse
        click(CGPoint(x: 200, y: 150))
        let frame = editor.selectedLayer?.frame ?? .zero
        XCTAssertEqual(frame.midX, 200, accuracy: 0.5)
        XCTAssertGreaterThan(frame.width, 20)
    }

    func testShiftDrawsArrowsAtFortyFiveDegrees() throws {
        editor.tool = .arrow
        drag(CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 30), flags: .shift)
        let arrow = try XCTUnwrap(editor.selectedLayer)
        XCTAssertEqual(arrow.kind, .arrow)
        XCTAssertEqual(arrow.end.y, 20, accuracy: 0.01)
    }

    func testBrushStrokesShareALayerAndTheEraserRubsThemOut() throws {
        editor.tool = .brush
        drag(CGPoint(x: 20, y: 20), CGPoint(x: 200, y: 20))
        drag(CGPoint(x: 20, y: 60), CGPoint(x: 200, y: 60))
        XCTAssertEqual(editor.document.layers.count, 1)
        XCTAssertEqual(editor.document.layers[0].strokes.count, 2)
        XCTAssertEqual(editor.tool, .brush, "the brush stays selected")

        editor.tool = .eraser
        drag(CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 80))
        XCTAssertEqual(editor.document.layers[0].strokes.last?.erase, true)
        // Rubbing where there's nothing drawn leaves no trace.
        drag(CGPoint(x: 300, y: 250), CGPoint(x: 350, y: 280))
        XCTAssertEqual(editor.document.layers[0].strokes.count, 3)
    }

    func testTextToolAddsTextAndTypesOnThePhoto() throws {
        editor.tool = .text
        click(CGPoint(x: 200, y: 100))
        let layer = try XCTUnwrap(editor.selectedLayer)
        XCTAssertEqual(layer.kind, .text)
        XCTAssertEqual(layer.center, CGPoint(x: 200, y: 100))
        XCTAssertEqual(canvas.editingTextID, layer.id)
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(field.selectedRange().length, (layer.text.content as NSString).length, "the placeholder is selected, so typing replaces it")
        field.insertText("Hello", replacementRange: field.selectedRange())
        XCTAssertEqual(editor.selectedLayer?.text.content, "Hello")
        // The field sits over the text, centred on it.
        XCTAssertEqual(field.frame.midX, 300, accuracy: 4)
        // Clicking elsewhere finishes; one undo takes the typing back.
        click(CGPoint(x: 20, y: 280))
        XCTAssertNil(canvas.editingTextID)
        XCTAssertFalse(window.firstResponder is NSTextView)
        editor.undo()
        XCTAssertEqual(editor.document.layers.first?.text.content, "Text")
    }

    func testDoubleClickEditsExistingTextAndEmptyTextIsRemoved() throws {
        var text = editor.newLayer(.text, at: CGPoint(x: 200, y: 150))
        text.text.content = "Sign"
        editor.addLayer(text)
        editor.tool = .adjust
        click(CGPoint(x: 200, y: 150))
        XCTAssertEqual(editor.tool, .select, "picking a layer from Adjust shows its settings")
        click(CGPoint(x: 200, y: 150), clicks: 2)
        XCTAssertEqual(canvas.editingTextID, text.id)
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(field.selectedRange().location, 4, "the cursor goes to the end")
        field.selectAll(nil)
        field.deleteBackward(nil)
        canvas.endEditingText()
        XCTAssertTrue(editor.document.layers.isEmpty)
    }

    func testCropHandlesAndDone() {
        editor.tool = .crop
        // Crop mode shows the whole photo at the same place.
        editor.setZoom(1)
        editor.panBy(100 - editor.pan.x, 100 - editor.pan.y)
        drag(CGPoint(x: 400, y: 300), CGPoint(x: 300, y: 250))
        XCTAssertEqual(editor.document.cropRect, CGRect(x: 0, y: 0, width: 300, height: 250))
        drag(CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 120))
        XCTAssertEqual(editor.document.cropRect, CGRect(x: 50, y: 20, width: 300, height: 250))
        key("\r", code: 36)
        XCTAssertEqual(editor.tool, .select)
        XCTAssertEqual(editor.document.outputSize, CGSize(width: 300, height: 250))
    }

    func testKeysPickToolsNudgeAndDelete() {
        key("t", code: 17)
        XCTAssertEqual(editor.tool, .text)
        key("v", code: 9)
        XCTAssertEqual(editor.tool, .select)
        let id = editor.addLayer(editor.newLayer(.rectangle))
        let before = editor.selectedLayer!.frame
        key("", code: 124, flags: .shift)
        XCTAssertEqual(editor.selectedLayer!.frame.minX, before.minX + 10, accuracy: 0.001)
        key("", code: 51)
        XCTAssertNil(editor.document.layers.first { $0.id == id })
        key("", code: 53)
        XCTAssertNil(editor.selection)
    }

    func testMarkToolsDrawBoxesAndHaveKeys() throws {
        for (character, code, kind) in [("x", UInt16(7), PhotoLayer.Kind.redact), ("p", 35, .pixelate), ("h", 4, .highlight)] {
            key(character, code: code)
            XCTAssertEqual(editor.tool.layerKind, kind)
            drag(CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 40))
            let layer = try XCTUnwrap(editor.selectedLayer)
            XCTAssertEqual(layer.kind, kind)
            XCTAssertEqual(layer.frame, CGRect(x: 10, y: 10, width: 100, height: 30))
            XCTAssertEqual(layer.pixelSize != nil, kind == .pixelate)
        }
    }

    func testDrawingDoesNotCrash() {
        editor.addLayer(editor.newLayer(.pixelate))
        editor.addLayer(editor.newLayer(.highlight))
        editor.addLayer(editor.newLayer(.text))
        editor.addLayer(editor.newLayer(.arrow))
        canvas.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        editor.tool = .crop
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        XCTAssertGreaterThan(rep.pixelsWide, 0)
    }
}

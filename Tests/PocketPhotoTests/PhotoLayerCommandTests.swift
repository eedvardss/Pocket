import AppKit
import XCTest
@testable import PocketPhoto

/// Groups, merging, arranging, copying and the canvas gestures that go with them.
@MainActor
final class PhotoLayerCommandTests: XCTestCase {
    private var editor: PhotoEditor!

    override func setUp() async throws {
        let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        editor = PhotoEditor(source: try PhotoSource(data: png, name: "grey"))
    }

    /// A filled box layer.
    private func box(_ frame: CGRect, _ color: RGBA = .red) -> UUID {
        var layer = PhotoLayer(kind: .rectangle)
        layer.frame = frame
        layer.shape.fill = color
        layer.shape.stroke = nil
        editor.selectedIDs = []
        return editor.addLayer(layer)
    }

    func testGroupingKeepsLayersTogetherAndSelectsThemAsOne() throws {
        let a = box(CGRect(x: 10, y: 10, width: 20, height: 20))
        let b = box(CGRect(x: 50, y: 10, width: 20, height: 20))
        let c = box(CGRect(x: 90, y: 10, width: 20, height: 20))
        editor.selectedIDs = [a, c]
        let group = try XCTUnwrap(editor.groupSelected())
        // The group sits where its topmost layer was: b is now below both.
        XCTAssertEqual(editor.document.layers.map(\.id), [b, a, c])
        XCTAssertEqual(editor.selectedGroup?.id, group)
        // Clicking one member selects the group; ⌘ picks the layer alone.
        editor.select(a)
        XCTAssertEqual(editor.selectedIDs, [a, c])
        editor.select(a, wholeGroup: false)
        XCTAssertEqual(editor.selectedIDs, [a])
        // Hiding or locking the group hides or locks its layers.
        editor.updateGroup(group) { $0.visible = false }
        XCTAssertNil(editor.layer(at: CGPoint(x: 20, y: 20), tolerance: 0))
        editor.updateGroup(group) { $0.visible = true; $0.locked = true }
        XCTAssertNil(editor.layer(at: CGPoint(x: 20, y: 20), tolerance: 0))
        editor.updateGroup(group) { $0.locked = false }
        editor.selectGroup(group)
        editor.ungroupSelected()
        XCTAssertNil(editor.document.groups)
        XCTAssertTrue(editor.document.layers.allSatisfy { $0.group == nil })
    }

    func testGroupOpacityAndBlendModesAreDrawn() throws {
        _ = box(CGRect(x: 0, y: 0, width: 400, height: 300), .white)
        let top = box(CGRect(x: 0, y: 0, width: 200, height: 300), RGBA(1, 0, 0))
        editor.selection = top
        editor.groupSelected()
        editor.updateGroup(editor.document.layers[1].group!) { $0.opacity = 0.5 }
        var image = try PhotoComposer.render(editor.document, source: editor.source, assets: { _ in nil })
        var p = pixel(image, 50, 50)
        XCTAssertEqual(p.g, 128, accuracy: 6, "half-faded red over white")
        editor.updateGroup(editor.document.layers[1].group!) { $0.opacity = 1 }
        editor.updateLayer(top) { $0.blend = .multiply }
        editor.updateLayer(editor.document.layers[0].id) { $0.shape.fill = RGBA(0, 0, 1) }
        image = try PhotoComposer.render(editor.document, source: editor.source, assets: { _ in nil })
        p = pixel(image, 50, 50)
        XCTAssertLessThan(p.r + p.g + p.b, 30, "red × blue is black")
    }

    func testMoveUpStepsOverWholeGroupsAndStaysInsideItsOwn() {
        let a = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        let c = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        editor.selectedIDs = [b, c]
        editor.groupSelected()
        editor.moveLayer(a, up: true)
        XCTAssertEqual(editor.document.layers.map(\.id), [b, c, a], "a jumps over the whole group")
        editor.moveLayer(b, up: true)
        XCTAssertEqual(editor.document.layers.map(\.id), [c, b, a], "b moves within its group")
        editor.moveLayer(b, up: true)
        XCTAssertEqual(editor.document.layers.map(\.id), [c, b, a], "and doesn't leave it")
        editor.selection = a
        editor.moveSelection(up: false, toEnd: true)
        XCTAssertEqual(editor.document.layers.map(\.id), [a, c, b])
    }

    func testDraggingInTheListJoinsAndLeavesGroups() {
        let a = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        let c = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        editor.selectedIDs = [b, c]
        let group = editor.groupSelected()!
        editor.reorderLayer(a, to: 1)
        XCTAssertEqual(editor.document.layers.map(\.id), [b, a, c])
        XCTAssertEqual(editor.layer(a)?.group, group, "dropped between two members, it joins")
        let d = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        editor.reorderLayer(a, to: editor.document.layers.count)
        XCTAssertEqual(editor.document.layers.last?.id, a)
        XCTAssertNil(editor.layer(a)?.group, "dropped away from the group, above another layer, it leaves")
        _ = d
    }

    func testMergeMakesOnePictureInPlace() throws {
        _ = box(CGRect(x: 0, y: 0, width: 10, height: 10))
        let a = box(CGRect(x: 100, y: 100, width: 50, height: 50), RGBA(1, 0, 0))
        let b = box(CGRect(x: 140, y: 120, width: 60, height: 20), RGBA(0, 0, 1))
        _ = box(CGRect(x: 300, y: 0, width: 10, height: 10))
        editor.selectedIDs = [a, b]
        editor.mergeSelected()
        XCTAssertEqual(editor.document.layers.count, 3)
        let merged = try XCTUnwrap(editor.selectedLayer)
        XCTAssertEqual(merged.kind, .image)
        XCTAssertEqual(editor.index(of: merged.id), 1, "where the merged layers were")
        XCTAssertEqual(merged.frame.minX, 98, accuracy: 0.5)
        XCTAssertEqual(merged.frame.maxX, 202, accuracy: 0.5)
        let image = try PhotoComposer.render(editor.document, source: editor.source, assets: { [editor] in editor!.assets[$0] })
        XCTAssertGreaterThan(pixel(image, 110, 110).r, 200)
        XCTAssertGreaterThan(pixel(image, 190, 130).b, 200)
        // Undo brings both back.
        editor.undo()
        XCTAssertNotNil(editor.layer(a))
        XCTAssertNotNil(editor.layer(b))
    }

    func testMergeDownAndRasterize() throws {
        let below = box(CGRect(x: 0, y: 0, width: 50, height: 50))
        var text = editor.newLayer(.text, at: CGPoint(x: 200, y: 150))
        text.text.content = "Hi"
        let id = editor.addLayer(text)
        editor.rasterize(id)
        XCTAssertEqual(editor.selectedLayer?.kind, .image)
        XCTAssertEqual(editor.selectedLayer?.name, "Hi")
        editor.mergeSelected()
        XCTAssertEqual(editor.document.layers.count, 1, "merged down into the box")
        XCTAssertNil(editor.layer(below))
    }

    func testAlignAndDistribute() {
        let a = box(CGRect(x: 10, y: 10, width: 20, height: 20))
        let b = box(CGRect(x: 100, y: 50, width: 40, height: 20))
        let c = box(CGRect(x: 300, y: 90, width: 20, height: 20))
        editor.selectedIDs = [a, b, c]
        editor.align(.top)
        XCTAssertEqual(editor.document.layers.map(\.frame.minY), [10, 10, 10])
        editor.distribute(horizontally: true)
        let frames = editor.document.layers.map(\.frame)
        XCTAssertEqual(frames[1].minX - frames[0].maxX, frames[2].minX - frames[1].maxX, accuracy: 0.001)
        // One thing on its own lines up with the photo.
        editor.selection = b
        editor.align(.centerX)
        XCTAssertEqual(editor.layer(b)!.frame.midX, 200, accuracy: 0.001)
    }

    func testCopyAndPasteLayersKeepsTheirGroupAndPictures() throws {
        let a = box(CGRect(x: 10, y: 10, width: 20, height: 20))
        let b = box(CGRect(x: 50, y: 10, width: 20, height: 20))
        editor.selectedIDs = [a, b]
        editor.groupSelected()
        let board = NSPasteboard(name: NSPasteboard.Name("photo-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        XCTAssertTrue(editor.copySelectedLayers(to: board))
        XCTAssertTrue(editor.pasteLayers(from: board))
        XCTAssertEqual(editor.document.layers.count, 4)
        XCTAssertEqual(editor.document.allGroups.count, 2, "pasted as a new group")
        let pasted = editor.selectedLayers
        XCTAssertEqual(pasted.count, 2)
        XCTAssertGreaterThan(pasted[0].frame.minX, 10, "offset so it doesn't land on itself")
        XCTAssertNotNil(editor.selectedGroup)
    }

    func testDuplicatingAWholeGroupMakesANewGroup() {
        let a = box(CGRect(x: 10, y: 10, width: 20, height: 20))
        let b = box(CGRect(x: 50, y: 10, width: 20, height: 20))
        editor.selectedIDs = [a, b]
        let group = editor.groupSelected()!
        editor.duplicateSelected()
        XCTAssertEqual(editor.document.allGroups.count, 2)
        XCTAssertNotEqual(editor.selectedGroup?.id, group)
        XCTAssertEqual(editor.document.layers.count, 4)
    }

    func testCropCancelPutsEverythingBack() {
        let a = box(CGRect(x: 10, y: 10, width: 20, height: 20))
        let before = editor.document
        editor.tool = .crop
        editor.setCrop(CGRect(x: 0, y: 0, width: 200, height: 100))
        editor.turn(clockwise: true)
        editor.cancelCrop()
        XCTAssertEqual(editor.tool, .select)
        XCTAssertEqual(editor.document.geometry, before.geometry)
        XCTAssertEqual(editor.layer(a)?.frame, before.layers[0].frame)
    }

    func testCropOrientationTurnsTheRatio() {
        editor.setCropAspect(.sixteenNine)
        XCTAssertGreaterThan(editor.document.cropRect.width, editor.document.cropRect.height)
        editor.toggleCropOrientation()
        XCTAssertLessThan(editor.document.cropRect.width, editor.document.cropRect.height)
    }

    func testOldProjectsWithoutGroupsOrNewStylesStillOpen() throws {
        var layer = PhotoLayer(kind: .text)
        layer.center = CGPoint(x: 5, y: 5)
        var document = PhotoDocument(sourceSize: CGSize(width: 10, height: 10))
        document.layers = [layer]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as! [String: Any]
        json.removeValue(forKey: "groups")
        var layers = json["layers"] as! [[String: Any]]
        layers[0].removeValue(forKey: "blend")
        layers[0].removeValue(forKey: "group")
        var text = layers[0]["text"] as! [String: Any]
        text.removeValue(forKey: "tracking")
        layers[0]["text"] = text
        json["layers"] = layers
        let decoded = try JSONDecoder().decode(PhotoDocument.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.groups)
        XCTAssertEqual(decoded.layers[0].effectiveBlend, .normal)
    }

    func testTextSpacingAndArrowStylesChangeTheDrawing() {
        var text = PhotoLayer(kind: .text)
        text.text.content = "Wide"
        text.text.size = 40
        let normal = LayerRenderer.bounds(of: text).width
        text.text.tracking = 50
        XCTAssertGreaterThan(LayerRenderer.bounds(of: text).width, normal + 40)
        text.text.content = "Two\nlines"
        let tight = LayerRenderer.bounds(of: text).height
        text.text.lineHeight = 2
        XCTAssertGreaterThan(LayerRenderer.bounds(of: text).height, tight * 1.5)
    }
}

/// The canvas gestures for several layers.
@MainActor
final class PhotoCanvasSelectionTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: PhotoCanvasView!
    private var editor: PhotoEditor!
    private let height: CGFloat = 600

    override func setUp() async throws {
        let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        editor = PhotoEditor(source: try PhotoSource(data: png, name: "clear"))
        editor.viewInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        canvas = PhotoCanvasView(editor: editor)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        window.makeFirstResponder(canvas)
        editor.setZoom(1)
        editor.panBy(100 - editor.pan.x, 100 - editor.pan.y)
        editor.tool = .select
    }

    override func tearDown() async throws { window.close() }

    private func mouse(_ type: NSEvent.EventType, _ p: CGPoint, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x + 100, y: height - p.y - 100), modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func drag(_ a: CGPoint, _ b: CGPoint, flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, a, flags: flags))
        for step in 1...8 {
            let t = CGFloat(step) / 8
            canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), flags: flags))
        }
        canvas.mouseUp(with: mouse(.leftMouseUp, b, flags: flags))
    }

    private func click(_ p: CGPoint, flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, p, flags: flags))
        canvas.mouseUp(with: mouse(.leftMouseUp, p, flags: flags))
    }

    private func box(_ frame: CGRect) -> UUID {
        var layer = PhotoLayer(kind: .rectangle)
        layer.frame = frame
        layer.shape.fill = .red
        editor.selectedIDs = []
        return editor.addLayer(layer)
    }

    func testShiftClickAndMarqueeSelectSeveral() {
        let a = box(CGRect(x: 10, y: 10, width: 30, height: 30))
        let b = box(CGRect(x: 100, y: 10, width: 30, height: 30))
        let c = box(CGRect(x: 250, y: 200, width: 30, height: 30))
        click(CGPoint(x: 20, y: 20))
        click(CGPoint(x: 110, y: 20), flags: .shift)
        XCTAssertEqual(editor.selectedIDs, [a, b])
        click(CGPoint(x: 350, y: 280))
        XCTAssertTrue(editor.selectedIDs.isEmpty, "clicking empty space deselects")
        drag(CGPoint(x: 0, y: 0), CGPoint(x: 140, y: 50))
        XCTAssertEqual(editor.selectedIDs, [a, b], "dragging out a box selects what it touches")
        XCTAssertFalse(editor.selectedIDs.contains(c))
    }

    func testMovingSeveralSnapsToThePhotoCentre() {
        let a = box(CGRect(x: 10, y: 10, width: 30, height: 30))
        // The box's centre lands 3 px off the photo's centre line and snaps onto it.
        drag(CGPoint(x: 20, y: 20), CGPoint(x: 20 + 172, y: 20))
        XCTAssertEqual(editor.layer(a)!.frame.midX, 200, accuracy: 0.001)
        // With ⌘ it moves freely.
        drag(CGPoint(x: 200, y: 20), CGPoint(x: 204, y: 20), flags: .command)
        XCTAssertEqual(editor.layer(a)!.frame.midX, 204, accuracy: 0.001, "⌘-drag doesn't snap")
    }

    func testOptionDragLeavesACopyBehind() {
        let a = box(CGRect(x: 10, y: 10, width: 30, height: 30))
        drag(CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 90), flags: .option)
        XCTAssertEqual(editor.document.layers.count, 2)
        XCTAssertEqual(editor.layer(a)?.frame.minX, 10, "the original stays")
        XCTAssertEqual(editor.selectedLayer?.frame.minX ?? 0, 70, accuracy: 0.5)
        editor.undo()
        XCTAssertEqual(editor.document.layers.count, 1, "copy and move are one undo step")
    }

    func testRotationHandleAndSideHandles() throws {
        let a = box(CGRect(x: 100, y: 100, width: 100, height: 50))
        editor.selection = a
        // The knob is 26 points above the top edge's middle; drag it to the right of the centre: a quarter turn.
        drag(CGPoint(x: 150, y: 74), CGPoint(x: 250, y: 125), flags: .shift)
        XCTAssertEqual(editor.layer(a)!.rotation, 90, accuracy: 0.001)
        editor.updateLayer(a) { $0.rotation = 0 }
        // The right edge's middle handle only changes the width.
        drag(CGPoint(x: 200, y: 125), CGPoint(x: 260, y: 140))
        let frame = try XCTUnwrap(editor.layer(a)?.frame)
        XCTAssertEqual(frame, CGRect(x: 100, y: 100, width: 160, height: 50))
    }
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
}

/// Fixes from review.
@MainActor
final class PhotoReviewFixTests: XCTestCase {
    private func editor() throws -> PhotoEditor {
        let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        return PhotoEditor(source: try PhotoSource(data: NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!, name: "white"))
    }

    func testFlippingMirrorsARotatedDrawingsTilt() {
        var document = PhotoDocument(sourceSize: CGSize(width: 200, height: 100))
        var drawing = PhotoLayer(kind: .drawing)
        drawing.strokes = [Stroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 10)], width: 4, color: .red)]
        drawing.rotation = 30
        document.layers = [drawing]
        document.flip(horizontal: true)
        XCTAssertEqual(document.layers[0].rotation, -30)
    }

    func testPixelateDoesNotRevealAHiddenGroup() throws {
        let editor = try editor()
        var box = PhotoLayer(kind: .rectangle)
        box.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        box.shape.fill = RGBA(1, 0, 0)
        box.shape.stroke = nil
        let id = editor.addLayer(box)
        editor.selection = id
        let group = try XCTUnwrap(editor.groupSelected())
        editor.updateGroup(group) { $0.visible = false }
        editor.selectedIDs = []
        var pixelate = PhotoLayer(kind: .pixelate)
        pixelate.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        pixelate.pixelSize = 20
        editor.addLayer(pixelate)
        let image = try PhotoComposer.render(editor.document, source: editor.source, assets: { _ in nil })
        let rep = NSBitmapImageRep(cgImage: image)
        let color = rep.colorAt(x: 100, y: 50)!.usingColorSpace(.sRGB)!
        XCTAssertGreaterThan(color.greenComponent, 0.9, "white photo blocks, not the hidden red box")
    }

    func testRasterizingAHiddenLayerLeavesIt() throws {
        let editor = try editor()
        let id = editor.addLayer(editor.newLayer(.text))
        editor.toggleVisible(id)
        editor.rasterize(id)
        XCTAssertNotNil(editor.layer(id), "not deleted")
    }
}

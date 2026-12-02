import AppKit
import CoreImage
import XCTest
@testable import PocketPhoto

/// A picture whose left half is red and right half is blue, with a green square at the top left.
private func testPhoto(width: Int = 80, height: Int = 40) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Core Graphics' y axis points up: the top of the picture is at y = height.
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
    context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: height - 10, width: 10, height: 10))
    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

/// The colour at (x, y), top-left origin.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
}

private func isRed(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.r > 200 && p.g < 60 && p.b < 60 }
private func isBlue(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.b > 200 && p.r < 60 && p.g < 60 }
private func isGreen(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.g > 200 && p.r < 60 && p.b < 60 }

final class PhotoGeometryTests: XCTestCase {
    func testTurnsAndFlipsCarryCropAndLayersWithThePhoto() throws {
        let source = try PhotoSource(data: testPhoto(), name: "test")
        XCTAssertEqual(source.size, CGSize(width: 80, height: 40))
        // A layer on the green square, and one on the blue half.
        var document = PhotoDocument(sourceSize: source.size)
        var green = PhotoLayer(kind: .rectangle)
        green.frame = CGRect(x: 2, y: 2, width: 6, height: 6)
        var blue = PhotoLayer(kind: .text)
        blue.center = CGPoint(x: 70, y: 30)
        document.layers = [green, blue]
        document.geometry.crop = CGRect(x: 40, y: 0, width: 40, height: 40)

        let sequences: [[(PhotoDocument) -> PhotoDocument]] = [
            [{ var d = $0; d.turn(clockwise: true); return d }],
            [{ var d = $0; d.turn(clockwise: false); return d }],
            [{ var d = $0; d.flip(horizontal: true); return d }],
            [{ var d = $0; d.flip(horizontal: false); return d }],
            [{ var d = $0; d.turn(clockwise: true); return d }, { var d = $0; d.flip(horizontal: true); return d }],
            [{ var d = $0; d.flip(horizontal: true); return d }, { var d = $0; d.turn(clockwise: true); return d },
             { var d = $0; d.turn(clockwise: true); return d }, { var d = $0; d.flip(horizontal: false); return d }],
        ]
        for (index, steps) in sequences.enumerated() {
            let turned = steps.reduce(document) { $1($0) }
            let image = try XCTUnwrap(PhotoPipeline.render(PhotoPipeline.process(source.full, turned), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
            XCTAssertEqual(CGSize(width: image.width, height: image.height), turned.orientedSize, "sequence \(index)")
            let greenCenter = CGPoint(x: turned.layers[0].frame.midX, y: turned.layers[0].frame.midY)
            XCTAssertTrue(isGreen(pixel(image, Int(greenCenter.x), Int(greenCenter.y))), "sequence \(index): layer left the green square")
            let blueCenter = turned.layers[1].center
            XCTAssertTrue(isBlue(pixel(image, Int(blueCenter.x), Int(blueCenter.y))), "sequence \(index): layer left the blue half")
            // The crop still covers the blue half.
            let crop = turned.cropRect
            XCTAssertTrue(isBlue(pixel(image, Int(crop.midX), Int(crop.midY))), "sequence \(index): crop moved off the blue half")
            XCTAssertEqual(crop.width * crop.height, 1600, "sequence \(index)")
        }
    }

    func testFourTurnsAndTwoFlipsComeBackUnchanged() {
        var document = PhotoDocument(sourceSize: CGSize(width: 300, height: 200))
        var layer = PhotoLayer(kind: .arrow)
        layer.start = CGPoint(x: 10, y: 20)
        layer.end = CGPoint(x: 100, y: 150)
        document.layers = [layer]
        document.geometry.crop = CGRect(x: 10, y: 10, width: 100, height: 50)
        var turned = document
        for _ in 0..<4 { turned.turn(clockwise: true) }
        turned.flip(horizontal: true)
        turned.flip(horizontal: true)
        XCTAssertEqual(turned, document)
    }

    func testResetGeometryBringsLayersBack() throws {
        let source = try PhotoSource(data: testPhoto(), name: "test")
        let editor = MainActor.assumeIsolated { PhotoEditor(source: source) }
        MainActor.assumeIsolated {
            var layer = PhotoLayer(kind: .rectangle)
            layer.frame = CGRect(x: 2, y: 2, width: 6, height: 6)
            editor.addLayer(layer)
            let before = editor.document
            editor.turn(clockwise: true)
            editor.flip(horizontal: true)
            editor.update { $0.geometry.straighten = 10 }
            editor.resetGeometry()
            XCTAssertEqual(editor.document, before)
        }
    }

    func testCropForRatioFitsAndCentres() {
        let document = PhotoDocument(sourceSize: CGSize(width: 400, height: 300))
        let square = document.crop(ratio: 1, around: CGPoint(x: 200, y: 150))
        XCTAssertEqual(square, CGRect(x: 50, y: 0, width: 300, height: 300))
        let wide = document.crop(ratio: 16.0 / 9, around: CGPoint(x: 390, y: 290))
        XCTAssertEqual(wide.width, 400, accuracy: 0.01)
        XCTAssertEqual(wide.maxY, 300, accuracy: 0.01)
    }

    func testStraightenStillFillsTheFrame() throws {
        let source = try PhotoSource(data: testPhoto(width: 200, height: 100), name: "test")
        var document = PhotoDocument(sourceSize: source.size)
        for angle in [-45.0, -12, 7.5, 30, 45] {
            document.geometry.straighten = angle
            document.geometry.perspectiveV = angle * 2
            document.geometry.perspectiveH = -angle
            let image = try XCTUnwrap(PhotoPipeline.render(PhotoPipeline.process(source.full, document), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
            for (x, y) in [(0, 0), (199, 0), (0, 99), (199, 99), (100, 50)] {
                XCTAssertEqual(pixel(image, x, y).a, 255, "angle \(angle): see-through at \(x),\(y)")
            }
        }
    }
}

final class PhotoAdjustmentTests: XCTestCase {
    private func grey() throws -> PhotoSource {
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        return try PhotoSource(data: NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!, name: "grey")
    }

    private func centre(_ source: PhotoSource, _ change: (inout PhotoDocument) -> Void) throws -> (r: Int, g: Int, b: Int, a: Int) {
        var document = PhotoDocument(sourceSize: source.size)
        change(&document)
        let image = try XCTUnwrap(PhotoPipeline.render(PhotoPipeline.process(source.full, document), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        return pixel(image, 8, 8)
    }

    func testEachSliderGoesTheRightWay() throws {
        let source = try grey()
        let base = try centre(source) { _ in }
        XCTAssertGreaterThan(try centre(source) { $0.adjust.exposure = 60 }.g, base.g + 20)
        XCTAssertLessThan(try centre(source) { $0.adjust.exposure = -60 }.g, base.g - 20)
        XCTAssertGreaterThan(try centre(source) { $0.adjust.brightness = 80 }.g, base.g + 10)
        let warm = try centre(source) { $0.adjust.temperature = 80 }
        XCTAssertGreaterThan(warm.r, warm.b + 20, "warmer is more red than blue")
        let cool = try centre(source) { $0.adjust.temperature = -80 }
        XCTAssertGreaterThan(cool.b, cool.r + 10, "cooler is more blue than red")
        let magenta = try centre(source) { $0.adjust.tint = 80 }
        XCTAssertLessThan(magenta.g, magenta.r, "positive tint is magenta")
        XCTAssertGreaterThan(try centre(source) { $0.adjust.shadows = 100 }.g, base.g)
    }

    func testEveryFilterRendersAndIntensityMixes() throws {
        let source = try PhotoSource(data: testPhoto(), name: "test")
        var document = PhotoDocument(sourceSize: source.size)
        for filter in PhotoFilter.allCases {
            document.filter = filter
            let image = PhotoPipeline.render(PhotoPipeline.process(source.full, document), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            XCTAssertEqual(image?.width, 80, filter.rawValue)
        }
        document.filter = .noir
        document.filterAmount = 0
        XCTAssertTrue(isRed(pixel(PhotoPipeline.render(PhotoPipeline.process(source.full, document), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!, 20, 20)))
        document.filterAmount = 100
        let mono = pixel(PhotoPipeline.render(PhotoPipeline.process(source.full, document), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!, 20, 20)
        XCTAssertLessThan(abs(mono.r - mono.g), 8, "noir is grey")
        XCTAssertEqual(PhotoPipeline.thumbnails(of: source.full).count, PhotoFilter.allCases.count)
    }
}

final class PhotoExportTests: XCTestCase {
    func testOutputHasFrameCropAndLayers() throws {
        let source = try PhotoSource(data: testPhoto(), name: "test")
        var document = PhotoDocument(sourceSize: source.size)
        document.geometry.crop = CGRect(x: 40, y: 0, width: 40, height: 40)
        document.frame.kind = .border
        document.frame.width = 10
        document.frame.color = RGBA(0, 1, 0)
        var box = PhotoLayer(kind: .rectangle)
        box.shape.fill = RGBA(1, 0, 0)
        box.shape.stroke = nil
        box.frame = CGRect(x: 60, y: 20, width: 10, height: 10)
        document.layers = [box]
        XCTAssertEqual(document.outputSize, CGSize(width: 48, height: 48))
        let image = try PhotoComposer.render(document, source: source, assets: { _ in nil })
        XCTAssertEqual(image.width, 48)
        XCTAssertTrue(isGreen(pixel(image, 1, 1)), "border")
        XCTAssertTrue(isBlue(pixel(image, 8, 8)), "the crop's blue half")
        // The layer at oriented (65, 25) lands at (65 - 40 + 4, 25 + 4).
        XCTAssertTrue(isRed(pixel(image, 29, 29)), "layer in place")

        let half = try PhotoComposer.render(document, source: source, assets: { _ in nil }, size: CGSize(width: 24, height: 24))
        XCTAssertEqual(half.width, 24)
        for format in PhotoExportFormat.allCases where format.isWritable {
            let data = try PhotoComposer.encode(image, as: format, quality: 0.8)
            XCTAssertNotNil(NSImage(data: data), format.title)
        }
    }

    func testRoundedCornersAreSeeThroughUnlessFlattened() throws {
        let source = try PhotoSource(data: testPhoto(), name: "test")
        var document = PhotoDocument(sourceSize: source.size)
        document.frame.cornerRadius = 40
        XCTAssertEqual(pixel(try PhotoComposer.render(document, source: source, assets: { _ in nil }), 0, 0).a, 0)
        let flat = try PhotoComposer.render(document, source: source, assets: { _ in nil }, background: CGColor(gray: 1, alpha: 1))
        XCTAssertEqual(pixel(flat, 0, 0).r, 255)
    }

    func testPolaroidLeavesRoomBelow() {
        var document = PhotoDocument(sourceSize: CGSize(width: 1000, height: 1000))
        document.frame.kind = .polaroid
        let inset = document.frameInsets
        XCTAssertGreaterThan(inset.bottom, inset.top * 3)
        XCTAssertEqual(inset.left, inset.right)
    }
}

final class PhotoLayerTests: XCTestCase {
    func testTextHasASizeAndCanBeHit() {
        var layer = PhotoLayer(kind: .text)
        layer.center = CGPoint(x: 100, y: 100)
        layer.text.size = 40
        let box = LayerRenderer.bounds(of: layer)
        XCTAssertGreaterThan(box.width, 40)
        XCTAssertEqual(box.midX, 100, accuracy: 0.5)
        XCTAssertTrue(LayerRenderer.hitTest(layer, CGPoint(x: 100, y: 100), tolerance: 0))
        layer.text.content = "Two\nlines"
        XCTAssertGreaterThan(LayerRenderer.bounds(of: layer).height, box.height * 1.5)
        for family in FontFamily.allCases {
            layer.text.font = family
            layer.text.italic = true
            XCTAssertGreaterThan(LayerRenderer.bounds(of: layer).width, 10, family.rawValue)
        }
    }

    func testLinesAreHitNearTheLineOnly() {
        var line = PhotoLayer(kind: .line)
        line.start = CGPoint(x: 0, y: 0)
        line.end = CGPoint(x: 100, y: 100)
        line.line.width = 4
        XCTAssertTrue(LayerRenderer.hitTest(line, CGPoint(x: 50, y: 52), tolerance: 2))
        XCTAssertFalse(LayerRenderer.hitTest(line, CGPoint(x: 80, y: 20), tolerance: 2))
    }

    func testRotatedBoxesAreHitInTheirOwnAxes() {
        var box = PhotoLayer(kind: .rectangle)
        box.frame = CGRect(x: 0, y: 40, width: 100, height: 20)
        box.rotation = 90
        XCTAssertTrue(LayerRenderer.hitTest(box, CGPoint(x: 50, y: 5), tolerance: 0))
        XCTAssertFalse(LayerRenderer.hitTest(box, CGPoint(x: 5, y: 50), tolerance: 0))
    }

    func testEraserOnlyRubsOutItsOwnDrawing() throws {
        var drawing = PhotoLayer(kind: .drawing)
        drawing.strokes = [Stroke(points: [CGPoint(x: 0, y: 20), CGPoint(x: 80, y: 20)], width: 10, color: RGBA(1, 0, 0)),
                           Stroke(points: [CGPoint(x: 40, y: 0), CGPoint(x: 40, y: 40)], width: 12, color: .black, erase: true)]
        var document = PhotoDocument(sourceSize: CGSize(width: 80, height: 40))
        document.layers = [drawing]
        let source = try PhotoSource(data: testPhoto(), name: "test")
        let image = try PhotoComposer.render(document, source: source, assets: { _ in nil })
        XCTAssertTrue(isRed(pixel(image, 60, 20)), "stroke kept")
        XCTAssertTrue(isBlue(pixel(image, 41, 20)), "stroke erased, the photo under it intact")
        XCTAssertTrue(isRed(pixel(image, 20, 20)))
    }
}

final class PhotoCanvasMathTests: XCTestCase {
    func testResizingKeepsTheOppositeCorner() {
        var layer = PhotoLayer(kind: .rectangle)
        layer.frame = CGRect(x: 10, y: 10, width: 100, height: 50)
        let frame = PhotoCanvasView.resized(layer, handle: 2, to: CGPoint(x: 210, y: 110), keepAspect: false, minimum: 1)
        XCTAssertEqual(frame, CGRect(x: 10, y: 10, width: 200, height: 100))
        let proportional = PhotoCanvasView.resized(layer, handle: 0, to: CGPoint(x: -90, y: 50), keepAspect: true, minimum: 1)
        XCTAssertEqual(proportional.maxX, 110, accuracy: 0.001)
        XCTAssertEqual(proportional.maxY, 60, accuracy: 0.001)
        XCTAssertEqual(proportional.width / proportional.height, 2, accuracy: 0.001)

        // Rotated a quarter turn: the corner opposite the handle stays where it was on the photo.
        layer.rotation = 90
        let before = LayerRenderer.corners(of: layer)
        var moved = layer
        moved.frame = PhotoCanvasView.resized(layer, handle: 2, to: CGPoint(x: before[2].x - 30, y: before[2].y + 40), keepAspect: false, minimum: 1)
        let after = LayerRenderer.corners(of: moved)
        XCTAssertEqual(after[0].x, before[0].x, accuracy: 0.001)
        XCTAssertEqual(after[0].y, before[0].y, accuracy: 0.001)
    }

    func testCropDragsStayInsideAndKeepTheRatio() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let start = CGRect(x: 100, y: 100, width: 100, height: 100)
        XCTAssertEqual(PhotoCanvasView.cropped(start, handle: .move, by: CGPoint(x: 500, y: -500), bounds: bounds, ratio: nil),
                       CGRect(x: 300, y: 0, width: 100, height: 100))
        let corner = PhotoCanvasView.cropped(start, handle: .corner(2), by: CGPoint(x: 400, y: 50), bounds: bounds, ratio: 1)
        XCTAssertEqual(corner.width, corner.height, accuracy: 0.001)
        XCTAssertLessThanOrEqual(corner.maxX, 400.001)
        XCTAssertLessThanOrEqual(corner.maxY, 300.001)
        XCTAssertEqual(corner.origin, start.origin)
        let edge = PhotoCanvasView.cropped(start, handle: .edge(0), by: CGPoint(x: 0, y: 95), bounds: bounds, ratio: nil)
        XCTAssertEqual(edge.height, 16)
        XCTAssertEqual(edge.maxY, 200)
    }

    func testSnappingToFortyFiveDegrees() {
        let snapped = PhotoCanvasView.snapped(CGPoint(x: 100, y: 8), from: .zero)
        XCTAssertEqual(snapped.y, 0, accuracy: 0.001)
        let diagonal = PhotoCanvasView.snapped(CGPoint(x: 100, y: 90), from: .zero)
        XCTAssertEqual(diagonal.x, diagonal.y, accuracy: 0.001)
    }
}

@MainActor
final class PhotoEditorTests: XCTestCase {
    func testSliderDragsAreOneUndoStep() throws {
        let editor = PhotoEditor(source: try PhotoSource(data: testPhoto(), name: "test"))
        for value in stride(from: 0.0, through: 50, by: 5) {
            editor.update(coalesce: "adjust.exposure") { $0.adjust.exposure = value }
        }
        editor.endCoalescing()
        editor.update(coalesce: "adjust.contrast") { $0.adjust.contrast = 20 }
        XCTAssertEqual(editor.document.adjust.exposure, 50)
        editor.undo()
        XCTAssertEqual(editor.document.adjust.contrast, 0)
        XCTAssertEqual(editor.document.adjust.exposure, 50)
        editor.undo()
        XCTAssertEqual(editor.document.adjust.exposure, 0)
        XCTAssertFalse(editor.canUndo)
        editor.redo()
        editor.redo()
        XCTAssertEqual(editor.document.adjust.contrast, 20)
    }

    func testLayerCommands() throws {
        let editor = PhotoEditor(source: try PhotoSource(data: testPhoto(), name: "test"))
        let first = editor.addLayer(editor.newLayer(.rectangle))
        let second = editor.addLayer(editor.newLayer(.text))
        editor.duplicate(second)
        XCTAssertEqual(editor.document.layers.count, 3)
        XCTAssertEqual(editor.document.layers[2].kind, .text)
        XCTAssertEqual(editor.selection, editor.document.layers[2].id)
        editor.moveLayer(first, up: true)
        XCTAssertEqual(editor.document.layers[1].id, first)
        editor.toggleLocked(first)
        editor.selection = first
        editor.deleteSelected()
        XCTAssertEqual(editor.document.layers.count, 3, "locked layers aren't deleted from the keyboard")
        editor.rename(second, to: "  Title ")
        XCTAssertEqual(editor.document.layers.first { $0.id == second }?.name, "Title")
        editor.deleteLayer(second)
        XCTAssertNil(editor.document.layers.first { $0.id == second })
        try editor.addImageLayer(data: testPhoto(width: 20, height: 10))
        XCTAssertEqual(editor.selectedLayer?.kind, .image)
        XCTAssertNotNil(editor.assets[editor.selectedLayer!.asset!])
    }

    func testCameraFitsAndZoomsAroundAPoint() throws {
        let editor = PhotoEditor(source: try PhotoSource(data: testPhoto(), name: "test"))
        editor.viewInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        editor.setViewSize(CGSize(width: 800, height: 600))
        XCTAssertEqual(editor.zoom, 8, "small photos stop at 800%")
        editor.setZoom(1, anchor: CGPoint(x: 400, y: 300))
        let anchor = editor.orientedPoint(fromView: CGPoint(x: 100, y: 100))
        editor.setZoom(4, anchor: CGPoint(x: 100, y: 100))
        let after = editor.orientedPoint(fromView: CGPoint(x: 100, y: 100))
        XCTAssertEqual(anchor.x, after.x, accuracy: 0.001)
        XCTAssertEqual(anchor.y, after.y, accuracy: 0.001)
    }

    func testProjectsRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("photo-projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PhotoProjects(root: root, keep: 2)
        let editor = PhotoEditor(source: try PhotoSource(data: testPhoto(), name: "beach"))
        editor.update { $0.adjust.vibrance = 30 }
        try editor.addImageLayer(data: testPhoto(width: 10, height: 10))
        try store.save(id: editor.projectID, name: editor.name, source: editor.source, document: editor.document,
                       assets: editor.assetData, thumbnail: editor.smallPicture())
        let loaded = try store.load(editor.projectID)
        XCTAssertEqual(loaded.document, editor.document)
        XCTAssertEqual(loaded.source.size, editor.source.size)
        XCTAssertEqual(loaded.assets.count, 1)
        XCTAssertEqual(store.list().first?.name, "beach")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.list()[0].thumbnail.path))
        // Only the newest two are kept.
        for _ in 0..<3 {
            let other = PhotoEditor(source: try PhotoSource(data: testPhoto(), name: "other"))
            try store.save(id: other.projectID, name: other.name, source: other.source, document: other.document, assets: [:], thumbnail: nil)
        }
        XCTAssertEqual(store.list().count, 2)
    }
}

final class PhotoMarkTests: XCTestCase {
    private func render(_ layers: [PhotoLayer]) throws -> CGImage {
        let source = try PhotoSource(data: testPhoto(), name: "test")
        var document = PhotoDocument(sourceSize: source.size)
        document.layers = layers
        return try PhotoComposer.render(document, source: source, assets: { _ in nil })
    }

    private func mark(_ kind: PhotoLayer.Kind, _ frame: CGRect, fill: RGBA? = nil, block: Double? = nil) -> PhotoLayer {
        var layer = PhotoLayer(kind: kind)
        layer.frame = frame
        layer.shape.stroke = nil
        layer.shape.fill = fill
        layer.pixelSize = block
        return layer
    }

    func testRedactionCoversWithASolidColour() throws {
        let image = try render([mark(.redact, CGRect(x: 30, y: 10, width: 20, height: 20), fill: .black)])
        let covered = pixel(image, 40, 20)
        XCTAssertEqual(covered.r + covered.g + covered.b, 0)
        XCTAssertTrue(isRed(pixel(image, 10, 20)))
    }

    func testHighlightTintsWithoutCovering() throws {
        // Yellow over red stays red (red × yellow), yellow over blue goes dark: a highlighter, not paint.
        let image = try render([mark(.highlight, CGRect(x: 0, y: 0, width: 80, height: 40), fill: .yellow)])
        XCTAssertTrue(isRed(pixel(image, 20, 20)))
        let blue = pixel(image, 60, 20)
        XCTAssertLessThan(blue.r + blue.g + blue.b, 120, "blue × yellow is nearly black")
        XCTAssertTrue(isGreen(pixel(image, 5, 5)), "green × yellow stays green")
    }

    func testPixelateMakesBlocksOfThePhotoAndTheLayersBelow() throws {
        // A white box under the pixelation, across the red/blue edge.
        var box = PhotoLayer(kind: .rectangle)
        box.frame = CGRect(x: 30, y: 0, width: 4, height: 40)
        box.shape.fill = .white
        box.shape.stroke = nil
        let image = try render([box, mark(.pixelate, CGRect(x: 20, y: 0, width: 40, height: 40), block: 20)])
        // Two blocks across: each one colour, mixing what's under it.
        let left = (pixel(image, 21, 5), pixel(image, 38, 35))
        XCTAssertEqual(left.0.r, left.1.r, accuracy: 3)
        XCTAssertEqual(left.0.b, left.1.b, accuracy: 3)
        XCTAssertGreaterThan(left.0.g, 20, "the white layer below is mixed in")
        XCTAssertGreaterThan(left.0.r, left.0.b, "left block is mostly red")
        let right = pixel(image, 50, 20)
        XCTAssertGreaterThan(right.b, right.r, "right block is blue")
        // Outside it the photo is untouched.
        XCTAssertTrue(isRed(pixel(image, 10, 20)))
        XCTAssertTrue(isBlue(pixel(image, 70, 20)))
    }

    func testMarksTurnWithThePhotoAndNeverRotate() {
        var document = PhotoDocument(sourceSize: CGSize(width: 300, height: 200))
        var layer = PhotoLayer(kind: .pixelate)
        layer.frame = CGRect(x: 10, y: 20, width: 100, height: 30)
        document.layers = [layer]
        document.turn(clockwise: true)
        XCTAssertEqual(document.layers[0].frame, CGRect(x: 150, y: 10, width: 30, height: 100))
        XCTAssertEqual(document.layers[0].rotation, 0)
    }

    func testOlderProjectsWithoutBlockSizesStillOpen() throws {
        let layer = PhotoLayer(kind: .rectangle)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layer)) as! [String: Any]
        json.removeValue(forKey: "pixelSize")
        let decoded = try JSONDecoder().decode(PhotoLayer.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.pixelSize)
    }
}

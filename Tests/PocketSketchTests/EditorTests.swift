import AppKit
import XCTest
@testable import PocketSketch

final class EditorTests: XCTestCase {
    private func rect(_ id: String, _ frame: CGRect) -> Shape {
        Shape(id: id, kind: .rectangle, frame: frame)
    }

    private func editor(_ shapes: [Shape]) -> SketchEditor {
        SketchEditor(document: SketchDocument(pages: [SketchPage(id: "p", name: "Page 1", shapes: shapes)]))
    }

    func testUndoRedoRestoresDocumentAndSelection() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 50, height: 50))])
        e.setSelection(["a"])
        e.nudge(10, 0)
        XCTAssertEqual(e.shape("a")?.x, 10)
        e.undoManager.undo()
        XCTAssertEqual(e.shape("a")?.x, 0)
        e.undoManager.redo()
        XCTAssertEqual(e.shape("a")?.x, 10)
        e.deleteSelection()
        XCTAssertNil(e.shape("a"))
        e.undoManager.undo()
        XCTAssertNotNil(e.shape("a"))
        XCTAssertEqual(e.selection, ["a"])
    }

    func testDragIsOneUndoStepWithSnapping() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 50, height: 50)), rect("b", CGRect(x: 200, y: 0, width: 50, height: 50))])
        e.setSelection(["a"])
        let session = TranslateSession(editor: e, start: CGPoint(x: 25, y: 25), duplicate: false)
        session.update(CGPoint(x: 80, y: 30), zoom: 1, axisLock: false, snap: true)
        // Top edge is 5pt from b's top edge: it snaps to 0.
        XCTAssertEqual(e.shape("a")?.y, 0)
        XCTAssertFalse(session.guides.isEmpty)
        session.update(CGPoint(x: 120, y: 60), zoom: 1, axisLock: true, snap: false)
        XCTAssertEqual(e.shape("a")?.y, 0, "⇧ locks to the dominant axis")
        session.end()
        XCTAssertEqual(e.shape("a")?.x, 95)
        e.undoManager.undo()
        XCTAssertEqual(e.shape("a")?.x, 0)
    }

    func testAltDragDuplicates() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 50, height: 50))])
        e.setSelection(["a"])
        let session = TranslateSession(editor: e, start: .zero, duplicate: true)
        session.update(CGPoint(x: 100, y: 0), zoom: 1, axisLock: false, snap: false)
        session.end()
        XCTAssertEqual(e.shapes.count, 2)
        XCTAssertEqual(e.shape("a")?.x, 0)
        XCTAssertEqual(e.selectedShapes.first?.x, 100)
    }

    func testResizeScalesStrokesAndFlips() {
        var stroke = Shape(id: "s", kind: .draw, frame: CGRect(x: 0, y: 0, width: 100, height: 50))
        stroke.points = [StrokePoint(x: 0, y: 0), StrokePoint(x: 100, y: 50)]
        let e = editor([stroke])
        e.setSelection(["s"])
        let session = ResizeSession(editor: e, handle: .bottomRight, box: e.selectionBox!)
        session.update(CGPoint(x: 200, y: 100), keepAspect: false, fromCentre: false)
        session.end()
        let resized = e.shape("s")!
        XCTAssertEqual(resized.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertEqual(resized.scale ?? 1, 2, accuracy: 0.001, "stroke width scales with the shape")
        XCTAssertEqual(resized.points?.last?.x ?? 0, 200, accuracy: 0.001)

        e.flip(horizontally: true)
        XCTAssertEqual(e.shape("s")?.points?.first?.x ?? 0, 200, accuracy: 0.001)
    }

    func testResizeWithShiftKeepsAspect() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 100, height: 50))])
        e.setSelection(["a"])
        let session = ResizeSession(editor: e, handle: .bottomRight, box: e.selectionBox!)
        session.update(CGPoint(x: 300, y: 60), keepAspect: true, fromCentre: false)
        session.end()
        XCTAssertEqual(e.shape("a")!.width / e.shape("a")!.height, 2, accuracy: 0.001)
    }

    func testRotateSnapsTo15Degrees() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 100, height: 100))])
        e.setSelection(["a"])
        let session = RotateSession(editor: e, start: CGPoint(x: 150, y: 50), box: e.selectionBox!)
        session.update(CGPoint(x: 50, y: 150).rotated(by: 0.05, around: CGPoint(x: 50, y: 50)), snap: true)
        session.end()
        let degrees = e.shape("a")!.rotation * 180 / .pi
        XCTAssertEqual(degrees.truncatingRemainder(dividingBy: 15), 0, accuracy: 0.001)
    }

    func testPartialEraserSplitsAStroke() {
        var stroke = Shape(id: "s", kind: .draw, frame: CGRect(x: 0, y: 0, width: 200, height: 1))
        stroke.points = [StrokePoint(x: 0, y: 0), StrokePoint(x: 200, y: 0)]
        let e = editor([stroke])
        e.eraserMode = .partial
        let session = EraseSession(editor: e, start: CGPoint(x: 100, y: -20), mode: .partial)
        session.update(CGPoint(x: 100, y: 20), zoom: 1)
        session.end()
        XCTAssertEqual(e.shapes.count, 2, "one stroke cut into two")
        XCTAssertTrue(e.shapes.allSatisfy { $0.width < 100 })
        e.undoManager.undo()
        XCTAssertEqual(e.shapes.count, 1)
    }

    func testWholeEraserRemovesTouchedShapesOnRelease() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 50, height: 50)), rect("b", CGRect(x: 200, y: 0, width: 50, height: 50))])
        let session = EraseSession(editor: e, start: CGPoint(x: -10, y: 25), mode: .whole)
        session.update(CGPoint(x: 10, y: 25), zoom: 1)
        XCTAssertEqual(session.pending, ["a"])
        XCTAssertEqual(e.shapes.count, 2, "dimmed until release")
        session.end()
        XCTAssertEqual(e.shapes.map(\.id), ["b"])
    }

    func testArrowBindsAndFollowsItsTarget() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 100, height: 100)), rect("b", CGRect(x: 300, y: 0, width: 100, height: 100))])
        let session = ArrowSession(editor: e, start: CGPoint(x: 50, y: 50), zoom: 1, line: false, noBinding: false, exact: false)
        session.update(CGPoint(x: 350, y: 50), zoom: 1, noBinding: false, exact: false)
        session.end()
        let arrow = e.shapes.first { $0.kind == .arrow }!
        XCTAssertEqual(arrow.startBinding?.shapeID, "a")
        XCTAssertEqual(arrow.endBinding?.shapeID, "b")
        let layout = Arrows.layout(arrow, shapes: e.lookup)
        // No arrowhead at the start: it stands off by half of each stroke width (1.75 + 1.75).
        XCTAssertEqual(layout.start.x, 103.5, accuracy: 0.01, "starts at a's right edge")
        XCTAssertLessThan(layout.end.x, 300, "stops short of b for the arrowhead")

        e.setSelection(["b"])
        e.nudge(0, 200)
        let moved = Arrows.layout(e.shapes.first { $0.kind == .arrow }!, shapes: e.lookup)
        XCTAssertGreaterThan(moved.end.y, 150, "the arrow followed b")
    }

    func testCommandKeyStopsBinding() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 100, height: 100))])
        let session = ArrowSession(editor: e, start: CGPoint(x: -100, y: 50), zoom: 1, line: false, noBinding: true, exact: false)
        session.update(CGPoint(x: 50, y: 50), zoom: 1, noBinding: true, exact: false)
        session.end()
        XCTAssertNil(e.shapes.first { $0.kind == .arrow }?.endBinding)
    }

    func testDuplicateKeepsBindingsBetweenCopies() {
        var arrow = Shape(id: "arrow", kind: .arrow, frame: .zero)
        SketchEditor.setArrowEnds(&arrow, start: CGPoint(x: 50, y: 50), end: CGPoint(x: 250, y: 50))
        arrow.startBinding = ArrowBinding(shapeID: "a", anchor: CGPoint(x: 0.5, y: 0.5), isPrecise: false)
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 100, height: 100)), arrow])
        e.setSelection(["a", "arrow"])
        e.duplicateSelection()
        let copies = e.selectedShapes
        let copiedRect = copies.first { $0.kind == .rectangle }!
        XCTAssertEqual(copies.first { $0.kind == .arrow }?.startBinding?.shapeID, copiedRect.id)
    }

    func testGroupsSelectTogether() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 10, height: 10)), rect("b", CGRect(x: 20, y: 0, width: 10, height: 10))])
        e.setSelection(["a", "b"])
        e.group()
        XCTAssertEqual(Set(e.expandGroups(["a"])), ["a", "b"])
        e.enterGroup(of: "a")
        XCTAssertEqual(e.expandGroups(["a"]), ["a"])
    }

    func testAlignAndDistribute() {
        let e = editor([rect("a", CGRect(x: 0, y: 0, width: 10, height: 10)), rect("b", CGRect(x: 100, y: 50, width: 10, height: 10)), rect("c", CGRect(x: 30, y: 20, width: 10, height: 10))])
        e.setSelection(["a", "b", "c"])
        e.align(.top)
        XCTAssertTrue(e.shapes.allSatisfy { $0.y == 0 })
        e.distribute(horizontally: true)
        XCTAssertEqual(e.shape("c")!.x, 50, accuracy: 0.001)
    }

    func testTextCommitAndFind() {
        let e = editor([])
        var text = e.newShape(.text, at: .zero, size: CGSize(width: 1, height: 1))
        text.id = "t"
        e.add([text])
        let attributed = NSMutableAttributedString(string: "Hello world", attributes: [.font: NSFont.systemFont(ofSize: 18)])
        attributed.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 18), range: NSRange(location: 0, length: 5))
        e.commitText("t", attributed: attributed)
        XCTAssertEqual(e.shape("t")?.text, "Hello world")
        XCTAssertNotNil(e.shape("t")?.richText, "bold is kept as rich text")
        XCTAssertGreaterThan(e.shape("t")!.width, 40, "auto-sized to the text")
        XCTAssertEqual(e.find("WORLD").map(\.shapeID), ["t"])

        e.commitText("t", attributed: NSAttributedString(string: "  "))
        XCTAssertNil(e.shape("t"), "empty text shapes are removed")
    }

    func testFreehandStrokeClosesWhenEndingNearItsStart() {
        let e = editor([])
        let session = FreehandSession(editor: e, kind: .draw, start: CGPoint(x: 50, y: 0), pressure: nil, isPen: false)
        for angle in stride(from: 0.2, through: 2 * Double.pi - 0.1, by: 0.2) {
            session.add(CGPoint(x: cos(angle) * 50, y: sin(angle) * 50), pressure: nil)
        }
        let shape = session.end(zoom: 1)
        XCTAssertEqual(shape?.isClosed, true)
        XCTAssertEqual(e.shapes.count, 1)
    }

    func testZoomKeepsTheAnchorFixed() {
        let e = editor([])
        let anchor = CGPoint(x: 300, y: 200)
        let before = e.screenToPage(anchor)
        e.zoom(to: 2.5, around: anchor)
        let after = e.screenToPage(anchor)
        XCTAssertEqual(before.x, after.x, accuracy: 0.0001)
        XCTAssertEqual(before.y, after.y, accuracy: 0.0001)
    }

    func testStoreSavesBacksUpAndRecovers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SketchStore(folder: folder)
        store.backupInterval = 0
        var document = SketchDocument()
        document.pages[0].shapes = [rect("a", CGRect(x: 0, y: 0, width: 1, height: 1))]
        try store.save(document)
        try store.save(document)
        XCTAssertFalse(store.backups().isEmpty)

        try Data("{broken".utf8).write(to: store.documentURL)
        let loaded = store.load()
        XCTAssertEqual(loaded.document.pages[0].shapes.map(\.id), ["a"])
        XCTAssertNotNil(loaded.notice)
    }
}

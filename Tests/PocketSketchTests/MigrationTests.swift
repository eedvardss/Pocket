import CoreGraphics
import Foundation
import XCTest
@testable import PocketSketch

final class MigrationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-sketch-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A small tldraw 1.x document using every shape type the old Sketch could create.
    private let sample = """
    {"id":"doc","name":"New Document","version":15.5,
     "pages":{
      "page2":{"id":"page2","name":"Second","childIndex":2,"shapes":{},"bindings":{}},
      "page1":{"id":"page1","name":"First","childIndex":1,"bindings":{
        "b1":{"id":"b1","fromId":"arrow1","toId":"rect1","handleId":"end","distance":0,"point":[0.5,0.5]}},
       "shapes":{
        "draw1":{"id":"draw1","type":"draw","parentId":"page1","childIndex":3,"point":[100,50],"rotation":0,
                 "style":{"color":"black","size":"small","dash":"draw","isFilled":false,"scale":1},
                 "points":[[0,0,0.5],[10,5,0.5],[30,20,0.5]],"isComplete":true},
        "rect1":{"id":"rect1","type":"rectangle","parentId":"page1","childIndex":1,"point":[0,0],"size":[200,100],
                 "label":"","labelPoint":[0.5,0.5],"style":{"color":"blue","size":"large","dash":"solid","isFilled":true}},
        "ell1":{"id":"ell1","type":"ellipse","parentId":"page1","childIndex":2,"point":[300,0],"radius":[40,20],
                "style":{"color":"red","size":"medium","dash":"dashed"}},
        "arrow1":{"id":"arrow1","type":"arrow","parentId":"page1","childIndex":4,"point":[400,400],"bend":0.5,
                  "decorations":{"end":"arrow"},
                  "handles":{"start":{"id":"start","point":[0,0]},"end":{"id":"end","point":[100,0],"bindingId":"b1"},"bend":{"id":"bend","point":[50,0]}},
                  "style":{"color":"black","size":"small","dash":"draw"}},
        "text1":{"id":"text1","type":"text","parentId":"page1","childIndex":5,"point":[10,300],"text":"hello",
                 "style":{"color":"black","size":"small","dash":"draw","font":"script","textAlign":"middle","scale":2}},
        "sticky1":{"id":"sticky1","type":"sticky","parentId":"page1","childIndex":6,"point":[500,500],"size":[200,200],"text":"",
                   "style":{"color":"black","size":"small","dash":"draw"}},
        "group1":{"id":"group1","type":"group","parentId":"page1","childIndex":7,"point":[0,600],"size":[50,50],"children":["g1"]},
        "g1":{"id":"g1","type":"rectangle","parentId":"group1","childIndex":1,"point":[0,600],"size":[50,50],"style":{"color":"green","size":"small","dash":"dotted"}},
        "img1":{"id":"img1","type":"image","parentId":"page1","childIndex":8,"point":[700,0],"size":[2,1],"assetId":"asset1","style":{}},
        "vid1":{"id":"vid1","type":"video","parentId":"page1","childIndex":9,"point":[0,0],"size":[1,1],"assetId":"none","style":{}}
       }}},
     "pageStates":{"page1":{"id":"page1","selectedIds":[],"camera":{"point":[-20,30],"zoom":0.5}}},
     "assets":{"asset1":{"id":"asset1","type":"image","name":"x.png","size":[2,1],
       "src":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwyZGQAgUAP/OUR8tAAAAABJRU5ErkJggg=="}}}
    """

    func testMigratesEveryShapeType() throws {
        let store = SketchStore(folder: folder)
        let document = try TldrawMigration.migrate(Data(sample.utf8), store: store)

        XCTAssertEqual(document.pages.map(\.name), ["First", "Second"])
        XCTAssertEqual(document.currentPageID, "page1")
        let page = document.pages[0]
        XCTAssertEqual(page.cameraX, -20)
        XCTAssertEqual(page.cameraY, 30)
        XCTAssertEqual(page.zoom, 0.5)

        // childIndex order, the group expanded in place, the video dropped.
        XCTAssertEqual(page.shapes.map(\.id), ["rect1", "ell1", "draw1", "arrow1", "text1", "sticky1", "g1", "img1"])
        let shapes = Dictionary(uniqueKeysWithValues: page.shapes.map { ($0.id, $0) })

        let draw = try XCTUnwrap(shapes["draw1"])
        XCTAssertEqual(draw.kind, .draw)
        XCTAssertEqual(draw.frame, CGRect(x: 100, y: 50, width: 30, height: 20))
        XCTAssertEqual(draw.points?.count, 3)
        XCTAssertEqual(draw.isPen, false)

        let rect = try XCTUnwrap(shapes["rect1"])
        XCTAssertEqual(rect.style.color, .blue)
        XCTAssertEqual(rect.style.size, .l)
        XCTAssertEqual(rect.style.dash, .solid)
        XCTAssertEqual(rect.style.fill, .semi)
        XCTAssertNil(rect.text)

        XCTAssertEqual(shapes["ell1"]?.frame, CGRect(x: 300, y: 0, width: 80, height: 40))
        XCTAssertEqual(shapes["ell1"]?.style.dash, .dashed)

        let arrow = try XCTUnwrap(shapes["arrow1"])
        XCTAssertEqual(arrow.style.endArrowhead, .arrow)
        XCTAssertEqual(arrow.style.startArrowhead, .none)
        XCTAssertEqual(arrow.bend ?? 0, 25, accuracy: 0.001)   // half of 100, times 0.5
        XCTAssertEqual(arrow.endBinding?.shapeID, "rect1")
        XCTAssertEqual(arrow.endBinding?.anchor.x ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(arrow.endBinding?.isPrecise, true)

        let text = try XCTUnwrap(shapes["text1"])
        XCTAssertEqual(text.text, "hello")
        XCTAssertEqual(text.style.font, .draw)
        XCTAssertEqual(text.scale, 2)
        XCTAssertEqual(text.autoSize, true)

        let note = try XCTUnwrap(shapes["sticky1"])
        XCTAssertEqual(note.kind, .note)
        XCTAssertEqual(note.style.color, .yellow)

        XCTAssertEqual(shapes["g1"]?.groupID, "group1")
        XCTAssertEqual(shapes["g1"]?.style.dash, .dotted)

        let image = try XCTUnwrap(shapes["img1"])
        let asset = try XCTUnwrap(document.assets[try XCTUnwrap(image.assetID)])
        XCTAssertEqual(asset.pixelWidth, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url(for: asset).path))
    }

    func testRejectsNonTldrawData() {
        XCTAssertThrowsError(try TldrawMigration.migrate(Data("{}".utf8), store: SketchStore(folder: folder)))
        XCTAssertThrowsError(try TldrawMigration.migrate(Data("not json".utf8), store: SketchStore(folder: folder)))
    }

    /// Optional check against a real old drawing: set POCKET_TLDRAW_SAMPLE to a copy of sketch.json.
    func testMigratesARealDocumentIfProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["POCKET_TLDRAW_SAMPLE"] else {
            throw XCTSkip("POCKET_TLDRAW_SAMPLE not set")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let document = try TldrawMigration.migrate(data, store: SketchStore(folder: folder))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let pages = try XCTUnwrap(raw["pages"] as? [String: [String: Any]])
        XCTAssertEqual(document.pages.count, pages.count)
        let expected = pages.values.flatMap { ($0["shapes"] as? [String: [String: Any]] ?? [:]).values }
            .filter { !["group", "video"].contains($0["type"] as? String) }.count
        XCTAssertEqual(document.pages.reduce(0) { $0 + $1.shapes.count }, expected)
        print("Migrated \(document.pages.count) pages, \(expected) shapes, \(document.assets.count) assets")
    }
}

extension MigrationTests {
    /// With POCKET_TLDRAW_SAMPLE and POCKET_RENDER_OUT set, renders each migrated page to PNG.
    func testRendersMigratedPagesIfProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["POCKET_TLDRAW_SAMPLE"],
              let out = ProcessInfo.processInfo.environment["POCKET_RENDER_OUT"]
        else { throw XCTSkip("POCKET_TLDRAW_SAMPLE and POCKET_RENDER_OUT not set") }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        SketchFonts.handwritingURL = repo.appendingPathComponent("Resources/Fonts/CaveatBrush.woff")
        let store = SketchStore(folder: folder)
        let document = try TldrawMigration.migrate(Data(contentsOf: URL(fileURLWithPath: path)), store: store)
        let renderer = SketchRenderer(theme: .light)
        renderer.image = { id in
            guard let asset = document.assets[id],
                  let source = CGImageSourceCreateWithURL(store.url(for: asset) as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        for (index, page) in document.pages.enumerated() {
            let shapes = page.shapes.map { shape -> Shape in
                var s = shape
                if s.kind == .text, s.autoSize ?? true { s.frame.size = TextLayout.textShapeSize(s) }
                return s
            }
            let png = try XCTUnwrap(SketchExport.png(shapes, renderer: renderer, scale: 1))
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("migrated-page-\(index + 1).png"))
        }
    }
}

import ImageIO

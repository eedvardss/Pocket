import AppKit
import XCTest
@testable import PocketSketch

/// Renders a showcase of every shape and style. Set POCKET_RENDER_OUT to a folder to
/// also write the PNG/PDF/SVG files for visual inspection.
final class RenderTests: XCTestCase {
    static func showcase() -> [Shape] {
        var shapes: [Shape] = []
        func style(_ color: SketchColor, _ size: SketchSize = .m, _ dash: SketchDash = .draw, _ fill: SketchFill = .none) -> ShapeStyle {
            var s = ShapeStyle()
            s.color = color; s.size = size; s.dash = dash; s.fill = fill
            return s
        }
        // Row 1: geo shapes in each dash style.
        let kinds: [ShapeKind] = [.rectangle, .ellipse, .diamond, .triangle]
        for (column, dash) in SketchDash.allCases.enumerated() {
            for (row, kind) in kinds.enumerated() {
                var shape = Shape(id: "geo-\(dash)-\(kind)", kind: kind, frame: CGRect(x: 40 + column * 200, y: 40 + row * 150, width: 160, height: 110), style: style(.blue, .m, dash))
                if row == 0 { shape.text = dash.rawValue.capitalized }
                shapes.append(shape)
            }
        }
        // Fills.
        for (index, fill) in SketchFill.allCases.enumerated() {
            shapes.append(Shape(id: "fill-\(fill)", kind: .rectangle, frame: CGRect(x: 880, y: 40 + index * 150, width: 160, height: 110), style: style([.red, .green, .violet, .orange][index], .m, .draw, fill)))
        }
        // Freehand strokes at every size, mouse and pen.
        for (index, size) in SketchSize.allCases.enumerated() {
            var stroke = Shape(id: "draw-\(size)", kind: .draw, frame: CGRect(x: 40, y: 660 + index * 46, width: 380, height: 30), style: style(.black, size))
            stroke.points = (0..<90).map { i in
                let t = CGFloat(i) / 89
                return StrokePoint(x: t * 380, y: 15 + sin(t * 9) * 12)
            }
            shapes.append(stroke)
            var pen = Shape(id: "pen-\(size)", kind: .draw, frame: CGRect(x: 460, y: 660 + index * 46, width: 380, height: 30), style: style(.violet, size))
            pen.isPen = true
            pen.points = (0..<90).map { i in
                let t = CGFloat(i) / 89
                return StrokePoint(x: t * 380, y: 15 + cos(t * 7) * 12, pressure: 0.2 + 0.7 * sin(t * .pi))
            }
            shapes.append(pen)
        }
        // Highlighter under text.
        var highlight = Shape(id: "highlight", kind: .highlight, frame: CGRect(x: 1080, y: 60, width: 300, height: 10), style: style(.yellow, .m))
        highlight.points = [StrokePoint(x: 0, y: 5), StrokePoint(x: 150, y: 4), StrokePoint(x: 300, y: 6)]
        var text = Shape(id: "text", kind: .text, frame: CGRect(x: 1080, y: 40, width: 1, height: 1), style: style(.black, .m))
        text.text = "Highlighted text"
        text.style.font = .sans
        text.autoSize = true
        text.frame.size = TextLayout.textShapeSize(text)
        shapes += [highlight, text]
        for (index, font) in SketchFont.allCases.enumerated() {
            var t = Shape(id: "font-\(font)", kind: .text, frame: CGRect(x: 1080, y: 120 + index * 50, width: 1, height: 1), style: style(.black, .m))
            t.style.font = font
            t.text = "\(font.rawValue.capitalized) font"
            t.frame.size = TextLayout.textShapeSize(t)
            shapes.append(t)
        }
        // Note.
        var note = Shape(id: "note", kind: .note, frame: CGRect(x: 1080, y: 340, width: 200, height: 200), style: style(.yellow, .m))
        note.text = "A sticky note with wrapped text"
        shapes.append(note)
        // Arrows: bound straight, curved, elbow, every head.
        let box1 = Shape(id: "box1", kind: .rectangle, frame: CGRect(x: 1400, y: 60, width: 140, height: 90), style: style(.black, .s, .solid))
        let box2 = Shape(id: "box2", kind: .ellipse, frame: CGRect(x: 1650, y: 260, width: 140, height: 90), style: style(.black, .s, .solid))
        shapes += [box1, box2]
        var straight = Shape(id: "arrow-straight", kind: .arrow, frame: .zero, style: style(.black, .m, .solid))
        straight.start = .zero; straight.end = CGPoint(x: 10, y: 10)
        straight.startBinding = ArrowBinding(shapeID: "box1", anchor: CGPoint(x: 0.5, y: 0.5), isPrecise: false)
        straight.endBinding = ArrowBinding(shapeID: "box2", anchor: CGPoint(x: 0.5, y: 0.5), isPrecise: false)
        straight.text = "label"
        var curved = straight
        curved.id = "arrow-curved"; curved.bend = 80; curved.text = nil; curved.style.color = .red
        var elbow = straight
        elbow.id = "arrow-elbow"; elbow.elbow = true; elbow.text = nil; elbow.style.color = .blue
        shapes += [straight, curved, elbow]
        for (index, head) in Arrowhead.allCases.enumerated() {
            var arrow = Shape(id: "head-\(head)", kind: .arrow, frame: CGRect(x: 1400, y: 420 + index * 40, width: 200, height: 1), style: style(.green, .m, .solid))
            arrow.start = .zero; arrow.end = CGPoint(x: 200, y: 0)
            arrow.style.startArrowhead = head; arrow.style.endArrowhead = head
            shapes.append(arrow)
        }
        var dashedArrow = Shape(id: "arrow-dashed", kind: .arrow, frame: CGRect(x: 1650, y: 420, width: 200, height: 100), style: style(.orange, .m, .dashed))
        dashedArrow.start = .zero; dashedArrow.end = CGPoint(x: 200, y: 100)
        shapes.append(dashedArrow)
        var rotated = Shape(id: "rotated", kind: .rectangle, frame: CGRect(x: 1650, y: 600, width: 160, height: 80), style: style(.lightRed, .l, .draw, .solid))
        rotated.rotation = .pi / 8
        rotated.text = "Rotated"
        shapes.append(rotated)
        return shapes
    }

    func testShowcaseRendersInEveryFormat() throws {
        let shapes = Self.showcase()
        for theme in [SketchTheme.light, .dark] {
            let renderer = SketchRenderer(theme: theme)
            let png = try XCTUnwrap(SketchExport.png(shapes, renderer: renderer, scale: 1))
            let pdf = try XCTUnwrap(SketchExport.pdf(shapes, renderer: renderer))
            let svg = SketchExport.svg(shapes, renderer: renderer, transparent: false)
            XCTAssertGreaterThan(png.count, 20_000)
            XCTAssertNotNil(PDFDataCheck.pages(pdf))
            XCTAssertTrue(svg.contains("<path"))
            XCTAssertFalse(svg.contains("nan"))
            if let folder = ProcessInfo.processInfo.environment["POCKET_RENDER_OUT"] {
                let base = URL(fileURLWithPath: folder).appendingPathComponent("showcase-\(theme.isDark ? "dark" : "light")")
                try png.write(to: base.appendingPathExtension("png"))
                try pdf.write(to: base.appendingPathExtension("pdf"))
                try svg.write(to: base.appendingPathExtension("svg"), atomically: true, encoding: .utf8)
            }
        }
    }

    func testPDFKeepsTextAsText() throws {
        var text = Shape(id: "t", kind: .text, frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        text.text = "Searchable words"
        text.frame.size = TextLayout.textShapeSize(text)
        let pdf = try XCTUnwrap(SketchExport.pdf([text], renderer: SketchRenderer(theme: .light)))
        XCTAssertTrue(PDFDataCheck.text(pdf).contains("Searchable"))
    }

    func testDashesFitEvenly() throws {
        let pattern = try XCTUnwrap(Dashes.pattern(style: .dashed, length: 100, strokeWidth: 2, closed: false))
        // Outset ends: n dashes and n-1 gaps fill the run plus one dash.
        let count = ((100 + pattern.dash) + pattern.gap) / (pattern.dash + pattern.gap)
        XCTAssertEqual(count, count.rounded(), accuracy: 0.001)
        XCTAssertNil(Dashes.pattern(style: .solid, length: 100, strokeWidth: 2, closed: false))
    }

    func testHandDrawnOutlineIsStable() {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 60), CGPoint(x: 0, y: 60)]
        let a = SketchyPath.polygon(corners, seed: "same", offset: 1, roundness: 4, passes: 2)
        let b = SketchyPath.polygon(corners, seed: "same", offset: 1, roundness: 4, passes: 2)
        let c = SketchyPath.polygon(corners, seed: "other", offset: 1, roundness: 4, passes: 2)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }
}

import PDFKit

enum PDFDataCheck {
    static func pages(_ data: Data) -> Int? { PDFDocument(data: data)?.pageCount }
    static func text(_ data: Data) -> String { PDFDocument(data: data)?.string ?? "" }
}

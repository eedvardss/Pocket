import AppKit
@testable import PocketSketch

enum ReadmePlan {
    /// A weekend plan: boxes joined by arrows, a decision, a sticky note, a doodled sun and a highlighted title.
    static func shapes() -> [Shape] {
        func style(_ color: SketchColor, _ size: SketchSize = .m, _ fill: SketchFill = .none) -> ShapeStyle {
            var s = ShapeStyle()
            s.color = color; s.size = size; s.fill = fill
            return s
        }
        func box(_ id: String, _ kind: ShapeKind, _ frame: CGRect, _ color: SketchColor, _ text: String, fill: SketchFill = .semi) -> Shape {
            var shape = Shape(id: id, kind: kind, frame: frame, style: style(color, .m, fill))
            shape.text = text
            return shape
        }
        func arrow(_ id: String, from: String, to: String, color: SketchColor = .white, label: String? = nil, bend: CGFloat = 0) -> Shape {
            var shape = Shape(id: id, kind: .arrow, frame: .zero, style: style(color, .m))
            shape.start = .zero; shape.end = CGPoint(x: 10, y: 10)
            shape.startBinding = ArrowBinding(shapeID: from, anchor: CGPoint(x: 0.5, y: 0.5), isPrecise: false)
            shape.endBinding = ArrowBinding(shapeID: to, anchor: CGPoint(x: 0.5, y: 0.5), isPrecise: false)
            shape.text = label
            shape.bend = bend
            return shape
        }
        var shapes: [Shape] = []
        var title = Shape(id: "title", kind: .text, frame: CGRect(x: 40, y: 20, width: 1, height: 1), style: style(.white, .xl))
        title.text = "Saturday plan"
        title.autoSize = true
        title.frame.size = TextLayout.textShapeSize(title)
        var highlight = Shape(id: "highlight", kind: .highlight, frame: CGRect(x: 36, y: 20 + title.frame.height * 0.55, width: title.frame.width + 10, height: 14),
                              style: style(.yellow, .l))
        highlight.points = [StrokePoint(x: 0, y: 7), StrokePoint(x: title.frame.width * 0.5, y: 5), StrokePoint(x: title.frame.width + 10, y: 8)]
        shapes += [highlight, title]
        shapes.append(box("coffee", .rectangle, CGRect(x: 40, y: 170, width: 200, height: 110), .lightBlue, "Coffee at 9"))
        shapes.append(box("weather", .diamond, CGRect(x: 340, y: 150, width: 220, height: 150), .orange, "Sunny?"))
        shapes.append(box("beach", .ellipse, CGRect(x: 680, y: 60, width: 210, height: 120), .green, "Beach"))
        shapes.append(box("museum", .rectangle, CGRect(x: 680, y: 290, width: 210, height: 110), .violet, "Museum"))
        shapes.append(box("dinner", .rectangle, CGRect(x: 360, y: 450, width: 200, height: 100), .red, "Dinner with Sam"))
        shapes.append(arrow("a1", from: "coffee", to: "weather"))
        shapes.append(arrow("a2", from: "weather", to: "beach", color: .green, label: "yes"))
        shapes.append(arrow("a3", from: "weather", to: "museum", color: .violet, label: "no"))
        shapes.append(arrow("a4", from: "beach", to: "dinner", color: .white))
        shapes.append(arrow("a5", from: "museum", to: "dinner", color: .white))
        var note = Shape(id: "note", kind: .note, frame: CGRect(x: 40, y: 380, width: 220, height: 180), style: style(.yellow))
        note.text = "Don't forget sunscreen and a book!"
        shapes.append(note)
        // A doodled sun beside the beach.
        var sun = Shape(id: "sun", kind: .draw, frame: CGRect(x: 960, y: 50, width: 120, height: 120), style: style(.yellow, .l))
        sun.points = (0...60).map { i in
            let t = CGFloat(i) / 60 * 2 * .pi
            return StrokePoint(x: 60 + cos(t) * 32, y: 60 + sin(t) * 32)
        }
        shapes.append(sun)
        for ray in 0..<8 {
            let angle = CGFloat(ray) / 8 * 2 * .pi
            var line = Shape(id: "ray-\(ray)", kind: .draw, frame: CGRect(x: 960, y: 50, width: 120, height: 120), style: style(.yellow, .m))
            line.points = [StrokePoint(x: 60 + cos(angle) * 44, y: 60 + sin(angle) * 44),
                           StrokePoint(x: 60 + cos(angle) * 58, y: 60 + sin(angle) * 58)]
            shapes.append(line)
        }
        return shapes
    }
}

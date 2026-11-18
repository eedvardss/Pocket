import CoreGraphics
import Foundation

/// Converts a tldraw 1.x document (the old web-based Sketch's sketch.json) into
/// a native SketchDocument. The original file is only read, never changed.
public enum TldrawMigration {
    public enum Failure: Error { case notATldrawDocument }

    public static func migrate(_ data: Data, store: SketchStore) throws -> SketchDocument {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pagesByID = root["pages"] as? [String: [String: Any]],
              !pagesByID.isEmpty
        else { throw Failure.notATldrawDocument }

        let pageStates = root["pageStates"] as? [String: [String: Any]] ?? [:]
        var assetRecords: [String: SketchAsset] = [:]

        // Image assets: data URLs become files in the store.
        var assetIDs: [String: String] = [:]
        for (id, asset) in root["assets"] as? [String: [String: Any]] ?? [:] {
            guard let source = asset["src"] as? String, let bytes = decodeDataURL(source),
                  let stored = try? store.addAsset(bytes)
            else { continue }
            assetRecords[stored.id] = stored
            assetIDs[id] = stored.id
        }

        var pages: [SketchPage] = []
        let orderedPages = pagesByID.values.sorted { number($0["childIndex"]) < number($1["childIndex"]) }
        for (index, page) in orderedPages.enumerated() {
            let pageID = page["id"] as? String ?? "page:\(index)"
            var native = SketchPage(id: pageID, name: page["name"] as? String ?? "Page \(index + 1)")
            let shapes = page["shapes"] as? [String: [String: Any]] ?? [:]
            let bindings = page["bindings"] as? [String: [String: Any]] ?? [:]
            native.shapes = convertShapes(shapes, pageID: pageID, bindings: bindings, assets: assetIDs)

            if let camera = (pageStates[pageID]?["camera"]) as? [String: Any] {
                let point = camera["point"] as? [Any] ?? []
                native.cameraX = point.count > 0 ? number(point[0]) : 0
                native.cameraY = point.count > 1 ? number(point[1]) : 0
                native.zoom = max(0.1, min(8, number(camera["zoom"], default: 1)))
            }
            pages.append(native)
        }
        var document = SketchDocument(pages: pages)
        document.assets = assetRecords
        return document
    }

    // MARK: Shapes

    private static func convertShapes(_ shapes: [String: [String: Any]], pageID: String, bindings: [String: [String: Any]], assets: [String: String]) -> [Shape] {
        // Draw order: children sorted by childIndex within their parent; groups expand in place.
        func children(of parent: String) -> [[String: Any]] {
            shapes.values
                .filter { ($0["parentId"] as? String ?? pageID) == parent }
                .sorted { number($0["childIndex"]) < number($1["childIndex"]) }
        }
        // Shapes whose parent no longer exists are treated as page-level (tldraw repairs the same way).
        let orphans = shapes.values.filter { shape in
            let parent = shape["parentId"] as? String ?? pageID
            return parent != pageID && shapes[parent] == nil
        }

        var result: [Shape] = []
        func visit(_ shape: [String: Any], groupID: String?) {
            if shape["type"] as? String == "group", let id = shape["id"] as? String {
                children(of: id).forEach { visit($0, groupID: id) }
                return
            }
            if var converted = convert(shape, bindings: bindings, assets: assets) {
                converted.groupID = groupID
                result.append(converted)
            }
        }
        (children(of: pageID) + orphans).forEach { visit($0, groupID: nil) }

        // tldraw anchors are normalised within the target's bounds expanded by 16 on every
        // side; the native model normalises within the target's own bounds.
        let frames = Dictionary(result.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        func nativeAnchor(_ binding: ArrowBinding?) -> ArrowBinding? {
            guard var binding, let target = frames[binding.shapeID] else { return nil }
            let padding: CGFloat = 16
            binding.anchor = CGPoint(
                x: target.width > 0 ? (binding.anchor.x * (target.width + 2 * padding) - padding) / target.width : 0.5,
                y: target.height > 0 ? (binding.anchor.y * (target.height + 2 * padding) - padding) / target.height : 0.5
            )
            return binding
        }
        for index in result.indices where result[index].kind == .arrow {
            result[index].startBinding = nativeAnchor(result[index].startBinding)
            result[index].endBinding = nativeAnchor(result[index].endBinding)
        }
        return result
    }

    private static func convert(_ shape: [String: Any], bindings: [String: [String: Any]], assets: [String: String]) -> Shape? {
        guard let type = shape["type"] as? String else { return nil }
        let id = shape["id"] as? String ?? Shape.newID()
        let origin = vector(shape["point"])
        let style = convertStyle(shape["style"] as? [String: Any] ?? [:])
        let label = (shape["label"] as? String) ?? (shape["text"] as? String)

        var result: Shape
        switch type {
        case "draw":
            let raw = (shape["points"] as? [[Any]] ?? []).map {
                StrokePoint(x: number($0.first), y: number($0.count > 1 ? $0[1] : 0), pressure: $0.count > 2 ? number($0[2]) : 0.5)
            }
            guard !raw.isEmpty else { return nil }
            result = Shape(id: id, kind: .draw, frame: .zero, style: style)
            result.points = raw
            // tldraw marks mouse input with a constant 0.5 pressure.
            result.isPen = raw.count > 1 && raw[1].pressure != 0.5
            // tldraw 1.x drew strokes at 1 + 1.5 × width; the native pen uses width + 1.
            // Scaling keeps migrated strokes exactly as thick as they were.
            let width = style.size.strokeWidth
            result.scale = (1 + width * 1.5) / (width + 1)
            let bounds = CGRect.bounding(raw.map(\.point))
            result.frame = CGRect(x: origin.x, y: origin.y, width: max(1, bounds.maxX), height: max(1, bounds.maxY))

        case "rectangle", "triangle":
            let size = vector(shape["size"])
            result = Shape(id: id, kind: type == "rectangle" ? .rectangle : .triangle, frame: CGRect(origin: origin, size: CGSize(width: size.x, height: size.y)), style: style)
            result.text = nonEmpty(label)

        case "ellipse":
            let radius = vector(shape["radius"])
            result = Shape(id: id, kind: .ellipse, frame: CGRect(x: origin.x, y: origin.y, width: radius.x * 2, height: radius.y * 2), style: style)
            result.text = nonEmpty(label)

        case "arrow":
            let handles = shape["handles"] as? [String: [String: Any]] ?? [:]
            let start = vector(handles["start"]?["point"])
            let end = vector(handles["end"]?["point"])
            var arrowStyle = style
            let decorations = shape["decorations"] as? [String: Any] ?? [:]
            arrowStyle.startArrowhead = decorations["start"] as? String == "arrow" ? .arrow : .none
            arrowStyle.endArrowhead = decorations["end"] as? String == "arrow" ? .arrow : .none
            let bounds = CGRect.bounding([start, end])
            result = Shape(id: id, kind: .arrow, frame: CGRect(x: origin.x + bounds.minX, y: origin.y + bounds.minY, width: max(1, bounds.width), height: max(1, bounds.height)), style: arrowStyle)
            result.start = start - CGPoint(x: bounds.minX, y: bounds.minY)
            result.end = end - CGPoint(x: bounds.minX, y: bounds.minY)
            // tldraw's bend is a fraction of half the arrow's length.
            let offset = start.distance(to: end) / 2 * number(shape["bend"])
            result.bend = abs(offset) < 10 ? 0 : offset
            result.text = nonEmpty(label)
            for (key, handle) in handles where key == "start" || key == "end" {
                guard let bindingID = handle["bindingId"] as? String, let binding = bindings[bindingID],
                      let target = binding["toId"] as? String
                else { continue }
                // Converted to native anchor space once every target's size is known (see convertShapes).
                let anchor = vector(binding["point"])
                let converted = ArrowBinding(shapeID: target, anchor: anchor, isPrecise: number(binding["distance"]) == 0)
                if key == "start" { result.startBinding = converted } else { result.endBinding = converted }
            }

        case "text":
            result = Shape(id: id, kind: .text, frame: CGRect(origin: origin, size: CGSize(width: 1, height: 1)), style: style)
            result.text = shape["text"] as? String ?? ""
            result.autoSize = true
            result.scale = number((shape["style"] as? [String: Any])?["scale"], default: 1)

        case "sticky":
            let size = vector(shape["size"])
            var noteStyle = style
            // tldraw drew black and white stickies as yellow.
            if noteStyle.color == .black || noteStyle.color == .white { noteStyle.color = .yellow }
            noteStyle.fill = .solid
            result = Shape(id: id, kind: .note, frame: CGRect(origin: origin, size: CGSize(width: max(size.x, 200), height: max(size.y, 200))), style: noteStyle)
            result.text = shape["text"] as? String ?? ""

        case "image":
            guard let assetID = shape["assetId"] as? String, let native = assets[assetID] else { return nil }
            let size = vector(shape["size"])
            result = Shape(id: id, kind: .image, frame: CGRect(origin: origin, size: CGSize(width: size.x, height: size.y)), style: style)
            result.assetID = native

        default:
            // Video and unknown shapes have no native equivalent.
            return nil
        }
        result.rotation = number(shape["rotation"])
        if shape["isLocked"] as? Bool == true { result.locked = true }
        return result
    }

    // MARK: Styles

    static func convertStyle(_ style: [String: Any]) -> ShapeStyle {
        var result = ShapeStyle()
        result.color = switch (style["color"] as? String)?.lowercased() {
        case "white": .white
        case "lightgray", "gray": .grey
        case "green": .green
        case "cyan": .lightBlue
        case "blue": .blue
        case "indigo": .lightViolet
        case "violet": .violet
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        default: .black
        }
        result.size = switch (style["size"] as? String)?.lowercased() {
        case "medium": .m
        case "large": .l
        default: .s
        }
        result.dash = SketchDash(rawValue: (style["dash"] as? String)?.lowercased() ?? "draw") ?? .draw
        result.fill = style["isFilled"] as? Bool == true ? .semi : .none
        result.font = switch (style["font"] as? String)?.lowercased() {
        case "sans": .sans
        case "serif": .serif
        case "mono": .mono
        default: .draw
        }
        result.align = switch (style["textAlign"] as? String)?.lowercased() {
        case "start", "justify": .start
        case "end": .end
        default: .middle
        }
        result.endArrowhead = .none
        return result
    }

    // MARK: Helpers

    private static func number(_ value: Any?, default fallback: CGFloat = 0) -> CGFloat {
        if let n = value as? NSNumber { return CGFloat(n.doubleValue) }
        return fallback
    }

    private static func vector(_ value: Any?) -> CGPoint {
        let list = value as? [Any] ?? []
        return CGPoint(x: list.count > 0 ? number(list[0]) : 0, y: list.count > 1 ? number(list[1]) : 0)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// Decodes `data:<type>;base64,<payload>`.
    static func decodeDataURL(_ url: String) -> Data? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
        let header = url[..<comma]
        let payload = String(url[url.index(after: comma)...])
        if header.hasSuffix(";base64") {
            return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        }
        return payload.removingPercentEncoding.map { Data($0.utf8) }
    }
}

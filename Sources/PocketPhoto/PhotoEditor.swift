import AppKit
import CoreImage
import ImageIO
import PocketCore

public enum PhotoTool: String, CaseIterable, Identifiable, Sendable {
    case select, crop, adjust, filters, text, rectangle, ellipse, arrow, line, redact, pixelate, highlight, brush, eraser, frame, layers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .select: "Select & Move"
        case .crop: "Crop & Rotate"
        case .adjust: "Adjust"
        case .filters: "Filters"
        case .text: "Text"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .arrow: "Arrow"
        case .line: "Line"
        case .redact: "Redact"
        case .pixelate: "Pixelate"
        case .highlight: "Highlight"
        case .brush: "Brush"
        case .eraser: "Eraser"
        case .frame: "Frame & Border"
        case .layers: "Layers"
        }
    }

    public var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .crop: "crop.rotate"
        case .adjust: "slider.horizontal.3"
        case .filters: "camera.filters"
        case .text: "textformat"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .redact: "rectangle.fill"
        case .pixelate: "checkerboard.rectangle"
        case .highlight: "highlighter"
        case .brush: "paintbrush.pointed"
        case .eraser: "eraser"
        case .frame: "photo.artframe"
        case .layers: "square.3.layers.3d"
        }
    }

    /// The single key that picks the tool.
    public var key: String? {
        switch self {
        case .select: "v"
        case .crop: "c"
        case .text: "t"
        case .rectangle: "r"
        case .ellipse: "o"
        case .arrow: "a"
        case .line: "l"
        case .redact: "x"
        case .pixelate: "p"
        case .highlight: "h"
        case .brush: "b"
        case .eraser: "e"
        default: nil
        }
    }

    /// The rail's groups, top to bottom.
    public static let groups: [[PhotoTool]] = [
        [.select, .crop],
        [.adjust, .filters],
        // Redact, pixelate and highlight share one button (`marks`), shown where redact is.
        [.text, .rectangle, .ellipse, .arrow, .line, .redact, .brush, .eraser],
        [.frame, .layers],
    ]

    /// The tools that hide or mark part of the picture.
    public static let marks: [PhotoTool] = [.redact, .pixelate, .highlight]

    /// The kind of layer this tool makes.
    public var layerKind: PhotoLayer.Kind? {
        switch self {
        case .text: .text
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .arrow: .arrow
        case .line: .line
        case .redact: .redact
        case .pixelate: .pixelate
        case .highlight: .highlight
        case .brush: .drawing
        default: nil
        }
    }
}

/// What a change to the photo itself (not its crop, frame or layers) is keyed on: only these redraw the
/// preview.
struct PhotoKey: Equatable {
    var geometry: Geometry
    var adjust: Adjustments
    var filter: PhotoFilter
    var amount: Double
}

extension PhotoDocument {
    var photoKey: PhotoKey {
        var geometry = geometry
        geometry.crop = nil
        return PhotoKey(geometry: geometry, adjust: adjust, filter: filter, amount: filterAmount)
    }
}

/// The open photo: its document, undo history, tool, selection, camera and live preview.
@MainActor
public final class PhotoEditor: ObservableObject {
    public let source: PhotoSource
    public let projectID: UUID
    public var name: String

    @Published public private(set) var document: PhotoDocument
    /// Opens on Adjust, the panel most photos need first.
    @Published public var tool: PhotoTool = .adjust { didSet { toolChanged(from: oldValue) } }
    /// Every selected layer. Clicking a grouped layer selects its whole group.
    @Published public var selectedIDs: Set<UUID> = []
    /// Groups folded shut in the layers list.
    @Published public var collapsedGroups: Set<UUID> = []
    /// Showing the photo without its adjustments and filter (held \ or the compare button).
    @Published public var comparing = false { didSet { if comparing { renderOriginal() } } }
    @Published public private(set) var originalPreview: CGImage?
    /// The crop's ratio turned the other way (portrait for landscape ratios).
    @Published public var cropPortrait = false
    /// Tab hides the rail, inspector and zoom bar.
    @Published public var panelsHidden = false {
        didSet {
            viewInsets = panelsHidden ? NSEdgeInsets(top: 48, left: 24, bottom: 24, right: 24) : Self.panelInsets
            if fitted { fit() }
        }
    }
    /// The photo with its settings, oriented, at preview size.
    @Published public private(set) var preview: CGImage?
    @Published public private(set) var thumbnails: [PhotoFilter: CGImage] = [:]
    @Published public var cropAspect: CropAspect = .free
    @Published public private(set) var zoom: CGFloat = 1
    @Published public private(set) var pan: CGPoint = .zero
    /// Bumped to put the cursor in the selected text layer's field.
    @Published public var focusText = 0
    /// Bumped on every change, for views that show undo state.
    @Published public private(set) var revision = 0
    /// Space is held: dragging pans.
    @Published public var panning = false

    public private(set) var assets: [String: CGImage] = [:]
    public private(set) var assetData: [String: Data] = [:]

    // Styles for new layers; editing a selected layer updates them too.
    @Published public var textStyle = TextStyle()
    @Published public var shapeStyle = ShapeStyle()
    @Published public var lineStyle = LineStyle()
    @Published public var brushColor: RGBA = .red
    @Published public var brushSize: Double = 12
    @Published public var eraserSize: Double = 40
    @Published public var redactColor: RGBA = .black
    @Published public var highlightColor: RGBA = .yellow
    @Published public var pixelSize: Double = 24

    /// The canvas's size and how much of it the floating panels cover.
    public private(set) var viewSize: CGSize = .zero
    public static let panelInsets = NSEdgeInsets(top: 56, left: 86, bottom: 80, right: 320)
    public var viewInsets = PhotoEditor.panelInsets
    /// Called after every change to the document (for saving).
    public var onChange: () -> Void = {}
    /// Called when a new preview is ready (the saved thumbnail is made from it).
    public var onPreview: () -> Void = {}

    private var undoStack: [PhotoDocument] = []
    private var redoStack: [PhotoDocument] = []
    private var coalesceKey: String?
    private var coalesceTime = Date.distantPast
    private var fitted = true
    private var lastThumbnailKey: PhotoKey?
    private var originalKey: Geometry?
    /// The document as it was when Crop was opened, for Esc.
    private var cropEntry: PhotoDocument?

    private let renderQueue = DispatchQueue(label: "Pocket.PhotoEditor.render", qos: .userInteractive)
    private var rendering = false
    private var renderAgain = false
    private let proxy: CIImage

    public init(source: PhotoSource, document: PhotoDocument? = nil, projectID: UUID = UUID(), assets: [String: Data] = [:]) {
        self.source = source
        self.projectID = projectID
        self.name = source.name
        self.document = document ?? PhotoDocument(sourceSize: source.size)
        proxy = CIImage(cgImage: source.preview)
        for (name, data) in assets { addAsset(name, data: data) }
        let side = min(source.size.width, source.size.height)
        textStyle.size = max(12, (side * 0.07).rounded())
        shapeStyle.strokeWidth = max(2, (side * 0.008).rounded())
        lineStyle.width = max(2, (side * 0.008).rounded())
        brushSize = max(2, (side * 0.01).rounded())
        eraserSize = max(6, (side * 0.04).rounded())
        pixelSize = max(4, (side * 0.025).rounded())
        schedulePreview()
    }

    /// The photo's shorter side, which sets the scale of sliders measured in pixels.
    public var scaleSide: CGFloat { min(source.size.width, source.size.height) }

    // MARK: History

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Changes the document. Changes with the same `coalesce` key in quick succession (a slider being
    /// dragged, typing) are one undo step; keys starting with "drag" last until `endCoalescing()`.
    public func update(coalesce key: String? = nil, _ body: (inout PhotoDocument) -> Void) {
        var next = document
        body(&next)
        guard next != document else { return }
        let now = Date()
        let continues = key != nil && key == coalesceKey && (key!.hasPrefix("drag") || now.timeIntervalSince(coalesceTime) < 1.2)
        if !continues {
            undoStack.append(document)
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        redoStack.removeAll()
        coalesceKey = key
        coalesceTime = now
        apply(next)
    }

    public func endCoalescing() { coalesceKey = nil }

    /// Takes back the change in progress without leaving a redo step (a click that drew nothing).
    public func discardChange() {
        guard let previous = undoStack.popLast() else { return }
        coalesceKey = nil
        apply(previous)
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        coalesceKey = nil
        apply(previous)
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        coalesceKey = nil
        apply(next)
    }

    private func apply(_ next: PhotoDocument) {
        let photoChanged = next.photoKey != document.photoKey
        let oldDisplay = displaySize
        document = next
        revision += 1
        let existing = Set(next.layers.map(\.id))
        if !selectedIDs.isSubset(of: existing) { selectedIDs.formIntersection(existing) }
        if photoChanged { schedulePreview() }
        if displaySize != oldDisplay { displayResized(from: oldDisplay) }
        onChange()
    }

    // MARK: Preview

    private func schedulePreview() {
        if rendering {
            renderAgain = true
            return
        }
        rendering = true
        let document = document, proxy = proxy, space = source.colorSpace
        renderQueue.async { [weak self] in
            let image = PhotoPipeline.render(PhotoPipeline.process(proxy, document), colorSpace: space)
            DispatchQueue.main.async {
                guard let self else { return }
                self.preview = image
                self.rendering = false
                self.onPreview()
                if self.renderAgain {
                    self.renderAgain = false
                    self.schedulePreview()
                } else if self.tool == .filters {
                    self.refreshThumbnails()
                }
            }
        }
    }

    /// Filter previews from the photo as it is now (turned and adjusted, without its filter).
    public func refreshThumbnails() {
        var key = document.photoKey
        key.filter = .original
        key.amount = 0
        guard key != lastThumbnailKey else { return }
        lastThumbnailKey = key
        let document = document, proxy = proxy
        renderQueue.async { [weak self] in
            let side = max(proxy.extent.width, proxy.extent.height)
            let factor = min(1, 360 / side)
            let small = proxy.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
            let processed = PhotoPipeline.process(small, document, filter: false)
            let thumbnails = PhotoPipeline.thumbnails(of: processed)
            DispatchQueue.main.async { self?.thumbnails = thumbnails }
        }
    }

    // MARK: Tools

    private func toolChanged(from old: PhotoTool) {
        guard old != tool else { return }
        endCoalescing()
        if tool == .filters { refreshThumbnails() }
        if old == .crop || tool == .crop {
            fit()
        }
        // Drawing tools keep a matching selection; the photo's own panels leave it alone.
        if let kind = tool.layerKind, let layer = selectedLayer, layer.kind != kind { selection = nil }
        if tool == .crop || tool == .eraser { selectedIDs = [] }
        if tool == .crop { cropEntry = document } else if old == .crop { cropEntry = nil }
        if tool == .crop { comparing = false }
    }

    // MARK: Camera

    /// What the canvas shows: the whole turned photo while cropping, the finished picture otherwise.
    public var displaySize: CGSize { tool == .crop ? document.orientedSize : document.outputSize }

    /// Oriented pixels to display space.
    public var orientedToDisplay: CGAffineTransform { tool == .crop ? .identity : document.orientedToOutput }

    /// Display space to the view (points, y down).
    public var displayTransform: CGAffineTransform {
        CGAffineTransform(translationX: pan.x, y: pan.y).scaledBy(x: zoom, y: zoom)
    }

    public func viewPoint(fromOriented point: CGPoint) -> CGPoint {
        point.applying(orientedToDisplay).applying(displayTransform)
    }

    public func orientedPoint(fromView point: CGPoint) -> CGPoint {
        point.applying(displayTransform.inverted()).applying(orientedToDisplay.inverted())
    }

    /// The part of the canvas not covered by the floating panels.
    public var availableRect: CGRect {
        let insets = viewInsets
        let rect = CGRect(x: insets.left, y: insets.top, width: viewSize.width - insets.left - insets.right,
                          height: viewSize.height - insets.top - insets.bottom)
        return rect.width > 80 && rect.height > 80 ? rect : CGRect(origin: .zero, size: viewSize)
    }

    public func setViewSize(_ size: CGSize) {
        guard size != viewSize else { return }
        let first = viewSize == .zero
        let oldArea = availableRect
        viewSize = size
        if first || fitted {
            fit()
        } else {
            // Keep what was in the middle of the free area in the middle.
            let area = availableRect
            pan = CGPoint(x: pan.x + area.midX - oldArea.midX, y: pan.y + area.midY - oldArea.midY)
        }
    }

    public func fit() {
        let area = availableRect, size = displaySize
        guard area.width > 0, size.width > 0, size.height > 0 else { return }
        let scale = min(area.width / size.width, area.height / size.height, 8)
        zoom = scale
        pan = CGPoint(x: (area.midX - size.width * scale / 2).rounded(), y: (area.midY - size.height * scale / 2).rounded())
        fitted = true
    }

    public static let zoomRange: ClosedRange<CGFloat> = 0.02...32

    /// Zooms keeping `anchor` (a view point; the centre of the free area by default) still.
    public func setZoom(_ value: CGFloat, anchor: CGPoint? = nil) {
        let target = min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let anchor = anchor ?? CGPoint(x: availableRect.midX, y: availableRect.midY)
        let point = CGPoint(x: (anchor.x - pan.x) / zoom, y: (anchor.y - pan.y) / zoom)
        zoom = target
        pan = CGPoint(x: anchor.x - point.x * target, y: anchor.y - point.y * target)
        fitted = false
    }

    public func zoomIn() { setZoom(zoom * 1.25) }
    public func zoomOut() { setZoom(zoom / 1.25) }

    public func panBy(_ dx: CGFloat, _ dy: CGFloat) {
        pan = CGPoint(x: pan.x + dx, y: pan.y + dy)
        fitted = false
    }

    /// The display grew or shrank (a frame, a crop): refit, or keep the picture's centre where it was.
    private func displayResized(from old: CGSize) {
        if fitted {
            fit()
        } else {
            let size = displaySize
            pan = CGPoint(x: pan.x + (old.width - size.width) * zoom / 2, y: pan.y + (old.height - size.height) * zoom / 2)
        }
    }

    // MARK: Status

    public var status: String {
        let output = document.outputSize
        return "\(Int(source.size.width)) × \(Int(source.size.height)) → \(Int(output.width)) × \(Int(output.height))"
    }

    // MARK: Selection

    /// The one selected layer's id, when exactly one is selected.
    public var selection: UUID? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }

    /// The one selected layer, when exactly one is selected.
    public var selectedLayer: PhotoLayer? {
        guard let selection else { return nil }
        return document.layers.first { $0.id == selection }
    }

    /// The selected layers, bottom to top.
    public var selectedLayers: [PhotoLayer] { document.layers.filter { selectedIDs.contains($0.id) } }

    /// The group whose layers are exactly the selection.
    public var selectedGroup: PhotoGroup? {
        guard let id = selectedLayers.first?.group, Set(document.members(of: id).map(\.id)) == selectedIDs else { return nil }
        return document.group(id)
    }

    public func index(of id: UUID) -> Int? { document.layers.firstIndex { $0.id == id } }

    public func layer(_ id: UUID) -> PhotoLayer? { document.layers.first { $0.id == id } }

    /// Selects a layer, or its whole group unless `wholeGroup` is off. `extend` adds it to the selection, or
    /// takes it out if it was already in.
    public func select(_ id: UUID, extend: Bool = false, wholeGroup: Bool = true) {
        guard let layer = layer(id) else { return }
        let ids: Set<UUID> = wholeGroup && layer.group != nil ? Set(document.members(of: layer.group!).map(\.id)) : [id]
        if extend {
            if ids.isSubset(of: selectedIDs) { selectedIDs.subtract(ids) } else { selectedIDs.formUnion(ids) }
        } else {
            selectedIDs = ids
        }
    }

    public func selectGroup(_ group: UUID, extend: Bool = false) {
        let ids = Set(document.members(of: group).map(\.id))
        selectedIDs = extend ? selectedIDs.union(ids) : ids
    }

    /// Every layer that can be touched.
    public func selectAll() {
        selectedIDs = Set(document.layers.filter { document.isVisible($0) && !document.isLocked($0) }.map(\.id))
    }

    /// The topmost visible, unlocked layer under `point` (oriented pixels).
    public func layer(at point: CGPoint, tolerance: CGFloat) -> PhotoLayer? {
        document.layers.reversed().first {
            document.isVisible($0) && !document.isLocked($0) && LayerRenderer.hitTest($0, point, tolerance: tolerance)
        }
    }

    /// The layers whose boxes touch `rect` (oriented pixels), for dragging out a selection.
    public func layers(in rect: CGRect) -> [PhotoLayer] {
        document.layers.filter { layer in
            guard document.isVisible(layer), !document.isLocked(layer) else { return false }
            let corners = LayerRenderer.corners(of: layer)
            let box = corners.dropFirst().reduce(CGRect(origin: corners[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            return box.intersects(rect)
        }
    }

    /// The box around the layers (rotation included).
    public func bounds(of layers: [PhotoLayer]) -> CGRect {
        layers.reduce(CGRect.null) { box, layer in
            LayerRenderer.corners(of: layer).reduce(box) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
    }

    // MARK: Layers

    public func updateLayer(_ id: UUID, coalesce key: String? = nil, _ body: (inout PhotoLayer) -> Void) {
        guard let index = index(of: id) else { return }
        update(coalesce: key) { body(&$0.layers[index]) }
        rememberStyle(of: document.layers[index])
    }

    /// Changes every selected layer at once (opacity, blend mode).
    public func updateSelected(coalesce key: String? = nil, _ body: (inout PhotoLayer) -> Void) {
        let ids = selectedIDs
        update(coalesce: key) { document in
            for index in document.layers.indices where ids.contains(document.layers[index].id) { body(&document.layers[index]) }
        }
    }

    /// New layers of the same kind start with the style last used.
    private func rememberStyle(of layer: PhotoLayer) {
        switch layer.kind {
        case .text:
            var style = layer.text
            style.content = textStyle.content
            if style != textStyle { textStyle = style }
        case .rectangle, .ellipse:
            if layer.shape != shapeStyle { shapeStyle = layer.shape }
        case .arrow, .line:
            if layer.line != lineStyle { lineStyle = layer.line }
        case .redact:
            if let fill = layer.shape.fill, fill != redactColor { redactColor = fill }
        case .highlight:
            if let fill = layer.shape.fill, fill != highlightColor { highlightColor = fill }
        case .pixelate:
            if let size = layer.pixelSize, size != pixelSize { pixelSize = size }
        default:
            break
        }
    }

    /// Adds a layer above the selection (inside its group when one layer of a group is selected), or on top.
    @discardableResult
    public func addLayer(_ layer: PhotoLayer, coalesce key: String? = nil) -> UUID {
        var layer = layer
        let anchor = selectedLayers.last
        update(coalesce: key) { document in
            if let anchor, let index = document.layers.firstIndex(where: { $0.id == anchor.id }) {
                if selectedIDs.count == 1 { layer.group = anchor.group }
                let above = layer.group == nil && anchor.group != nil
                    ? (document.layers.lastIndex { $0.group == anchor.group } ?? index) + 1 : index + 1
                document.layers.insert(layer, at: above)
            } else {
                document.layers.append(layer)
            }
            document.normalizeGroups()
        }
        selection = layer.id
        return layer.id
    }

    public func deleteLayer(_ id: UUID) {
        update {
            $0.layers.removeAll { $0.id == id }
            $0.normalizeGroups()
        }
    }

    /// Deletes the selected layers that aren't locked.
    public func deleteSelected() {
        let ids = Set(selectedLayers.filter { !document.isLocked($0) }.map(\.id))
        guard !ids.isEmpty else { return }
        update {
            $0.layers.removeAll { ids.contains($0.id) }
            $0.normalizeGroups()
        }
    }

    public func deleteGroup(_ group: UUID) {
        update {
            $0.layers.removeAll { $0.group == group }
            $0.normalizeGroups()
        }
    }

    public func duplicate(_ id: UUID) {
        selection = id
        duplicateSelected()
    }

    /// Copies of the selected layers, just above each one, offset a little unless `offset` is off (an
    /// ⌥-drag moves them itself). A whole group is copied as a new group.
    @discardableResult
    public func duplicateSelected(offset: Bool = true, coalesce key: String? = nil) -> [UUID] {
        let originals = selectedLayers
        guard !originals.isEmpty else { return [] }
        let step = offset ? max(8, scaleSide * 0.03) : 0
        var newGroup: PhotoGroup?
        if let group = selectedGroup {
            newGroup = PhotoGroup(name: "\(group.name) copy")
            newGroup!.opacity = group.opacity
        }
        var copies: [UUID] = []
        update(coalesce: key) { document in
            if let newGroup { document.groups = (document.groups ?? []) + [newGroup] }
            for original in originals.reversed() {
                guard let index = document.layers.firstIndex(where: { $0.id == original.id }) else { continue }
                var copy = original
                copy.id = UUID()
                copy.locked = false
                if let newGroup { copy.group = newGroup.id }
                copy.offset(by: CGPoint(x: step, y: step))
                document.layers.insert(copy, at: index + 1)
                copies.append(copy.id)
            }
            document.normalizeGroups()
        }
        selectedIDs = Set(copies)
        return copies
    }

    /// Moves every selected, unlocked layer.
    public func offsetSelected(by delta: CGPoint, coalesce key: String? = nil) {
        let ids = Set(selectedLayers.filter { !document.isLocked($0) }.map(\.id))
        update(coalesce: key) { document in
            for index in document.layers.indices where ids.contains(document.layers[index].id) {
                document.layers[index].offset(by: delta)
            }
        }
    }

    public func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        guard !selectedIDs.isEmpty else { return }
        // Arrow keys move by screen points, so a nudge looks the same at any zoom.
        offsetSelected(by: CGPoint(x: dx / zoom, y: dy / zoom), coalesce: "nudge")
    }

    public func toggleVisible(_ id: UUID) { updateLayer(id) { $0.visible.toggle() } }
    public func toggleLocked(_ id: UUID) { updateLayer(id) { $0.locked.toggle() } }

    /// ⌥-clicking an eye: show only this layer, or everything again.
    public func showOnly(_ id: UUID) {
        let othersHidden = document.layers.allSatisfy { $0.id == id || !$0.visible }
        update { document in
            for index in document.layers.indices {
                document.layers[index].visible = othersHidden || document.layers[index].id == id
            }
        }
    }

    public func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateLayer(id) { $0.name = trimmed }
    }

    // MARK: Stacking order

    /// The stack as units: a lone layer, or a group's layers together. Bottom to top.
    private func units(_ layers: [PhotoLayer]) -> [[PhotoLayer]] {
        var units: [[PhotoLayer]] = []
        for layer in layers {
            if let group = layer.group, let last = units.last?.last, last.group == group {
                units[units.count - 1].append(layer)
            } else {
                units.append([layer])
            }
        }
        return units
    }

    /// Moves a layer one step towards the front or back. Inside a group it moves among the group's
    /// layers; a layer outside steps over a whole group.
    public func moveLayer(_ id: UUID, up: Bool) {
        selection = id
        moveSelection(up: up)
        selection = id
    }

    /// ⌘] and ⌘[: one step. With `toEnd`, all the way (⇧⌘] and ⇧⌘[).
    public func moveSelection(up: Bool, toEnd: Bool = false) {
        let ids = selectedIDs
        guard !ids.isEmpty else { return }
        update { document in
            let selected = document.layers.filter { ids.contains($0.id) }
            if let group = selected.first?.group, selected.allSatisfy({ $0.group == group }),
               Set(document.members(of: group).map(\.id)) != ids {
                // Within the group.
                var members = document.members(of: group)
                Self.shift(&members, ids: ids, up: up, toEnd: toEnd)
                var iterator = members.makeIterator()
                for index in document.layers.indices where document.layers[index].group == group {
                    document.layers[index] = iterator.next()!
                }
                return
            }
            var units = units(document.layers)
            let chosen = units.indices.filter { units[$0].contains { ids.contains($0.id) } }
            guard !chosen.isEmpty else { return }
            var flags = units.indices.map { chosen.contains($0) }
            Self.shiftFlags(&units, &flags, up: up, toEnd: toEnd)
            document.layers = units.flatMap { $0 }
            document.normalizeGroups()
        }
    }

    private static func shift(_ layers: inout [PhotoLayer], ids: Set<UUID>, up: Bool, toEnd: Bool) {
        var flags = layers.map { ids.contains($0.id) }
        var wrapped = layers.map { [$0] }
        shiftFlags(&wrapped, &flags, up: up, toEnd: toEnd)
        layers = wrapped.flatMap { $0 }
    }

    /// Moves the flagged items one place (or to the end) in that direction, keeping their order.
    private static func shiftFlags<T>(_ items: inout [T], _ flags: inout [Bool], up: Bool, toEnd: Bool) {
        if toEnd {
            let chosen = items.indices.filter { flags[$0] }.map { items[$0] }
            let rest = items.indices.filter { !flags[$0] }.map { items[$0] }
            items = up ? rest + chosen : chosen + rest
            flags = up ? Array(repeating: false, count: rest.count) + Array(repeating: true, count: chosen.count)
                       : Array(repeating: true, count: chosen.count) + Array(repeating: false, count: rest.count)
            return
        }
        let order = up ? Array(items.indices.reversed()) : Array(items.indices)
        for index in order where flags[index] {
            let target = up ? index + 1 : index - 1
            guard items.indices.contains(target), !flags[target] else { continue }
            items.swapAt(index, target)
            flags.swapAt(index, target)
        }
    }

    /// Drops a layer at a place in the stack (the layers list). Dropped between two layers of a group, it
    /// joins the group; dropped outside its group, it leaves it.
    public func reorderLayer(_ id: UUID, to newIndex: Int) {
        guard let index = index(of: id) else { return }
        update { document in
            var layer = document.layers.remove(at: index)
            let target = min(max(0, newIndex), document.layers.count)
            let below = target > 0 ? document.layers[target - 1].group : nil
            let above = target < document.layers.count ? document.layers[target].group : nil
            if let below, below == above {
                layer.group = below
            } else if let group = layer.group, group != below, group != above {
                layer.group = nil
            }
            document.layers.insert(layer, at: target)
            document.normalizeGroups()
        }
    }

    // MARK: Groups

    /// Puts the selected layers in a new group (⌘G), where the topmost of them is.
    @discardableResult
    public func groupSelected() -> UUID? {
        let ids = selectedIDs
        guard !ids.isEmpty else { return nil }
        let group = PhotoGroup(name: "Group \((document.groups?.count ?? 0) + 1)")
        update { document in
            document.groups = (document.groups ?? []) + [group]
            for index in document.layers.indices where ids.contains(document.layers[index].id) {
                document.layers[index].group = group.id
            }
            document.normalizeGroups()
        }
        selectedIDs = ids
        return group.id
    }

    /// Takes the selected layers' groups apart (⇧⌘G). The layers stay where they are.
    public func ungroupSelected() {
        let groups = Set(selectedLayers.compactMap(\.group))
        guard !groups.isEmpty else { return }
        update { document in
            for index in document.layers.indices where groups.contains(document.layers[index].group ?? UUID()) {
                document.layers[index].group = nil
            }
            document.normalizeGroups()
        }
    }

    public func updateGroup(_ id: UUID, coalesce key: String? = nil, _ body: (inout PhotoGroup) -> Void) {
        update(coalesce: key) { document in
            guard let index = document.groups?.firstIndex(where: { $0.id == id }) else { return }
            body(&document.groups![index])
        }
    }

    public func renameGroup(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateGroup(id) { $0.name = trimmed }
    }

    public func toggleCollapsed(_ group: UUID) {
        if collapsedGroups.contains(group) { collapsedGroups.remove(group) } else { collapsedGroups.insert(group) }
    }

    // MARK: Merging

    /// Draws the selected layers into one picture layer (Merge Layers, ⌥⌘E). With one layer selected it
    /// merges it with the layer under it (Merge Down).
    public func mergeSelected() {
        var ids = selectedLayers.map(\.id)
        if ids.count == 1, let index = index(of: ids[0]), index > 0 {
            ids.insert(document.layers[index - 1].id, at: 0)
        }
        guard ids.count >= 2 else { return }
        merge(ids, name: "Merged")
    }

    /// Turns one layer (text, a shape, a drawing) into a picture, so it can be merged or erased like one.
    public func rasterize(_ id: UUID) {
        guard let layer = layer(id), layer.kind != .image else { return }
        merge([id], name: layer.displayName)
    }

    private func merge(_ ids: [UUID], name: String) {
        let chosen = document.layers.filter { ids.contains($0.id) }
        let visible = chosen.filter { document.isVisible($0) }
        guard let topIndex = chosen.last.flatMap({ index(of: $0.id) }) else { return }
        var box = bounds(of: visible)
        // Room for text shadows.
        let shadowRoom = visible.filter { $0.kind == .text && $0.text.shadow }.map { $0.text.size * 0.25 }.max() ?? 0
        box = box.insetBy(dx: -shadowRoom - 2, dy: -shadowRoom - 2).integral
        let sharedGroup = Set(chosen.map(\.group)).count == 1 ? chosen.first?.group : nil
        var picture: (CGImage, Data)?
        if !visible.isEmpty, box.width >= 1, box.height >= 1 {
            let scale = min(1, 8192 / max(box.width, box.height))
            let width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
            if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: scale, y: -scale)
                context.translateBy(x: -box.minX, y: -box.minY)
                let assets = assets
                let backing = preview.map { LayerRenderer.Backing(image: $0, rect: document.orientedBounds) }
                // A merged group keeps its opacity; one or two layers of a group don't take it.
                let groups = sharedGroup != nil && selectedGroup?.id == sharedGroup ? document.allGroups : []
                LayerRenderer.draw(visible, groups: groups, in: context, assets: { assets[$0] }, backing: backing)
                if let image = context.makeImage(), let data = try? PhotoComposer.encode(image, as: .png, quality: 1) {
                    picture = (image, data)
                }
            }
        }
        // Nothing visible to draw (hidden layers): leave them be rather than delete them.
        guard picture != nil else { return }
        var merged: PhotoLayer?
        if let picture {
            let asset = UUID().uuidString
            assets[asset] = picture.0
            assetData[asset] = picture.1
            var layer = PhotoLayer(kind: .image, name: name)
            layer.asset = asset
            layer.frame = box
            layer.group = selectedGroup?.id == sharedGroup && sharedGroup != nil && chosen.count == document.members(of: sharedGroup!).count
                ? nil : sharedGroup
            merged = layer
        }
        update { document in
            let insertAt = document.layers[..<topIndex].filter { !ids.contains($0.id) }.count
            document.layers.removeAll { ids.contains($0.id) }
            if let merged { document.layers.insert(merged, at: insertAt) }
            document.normalizeGroups()
        }
        selectedIDs = merged.map { [$0.id] } ?? []
    }

    // MARK: Align and distribute

    public enum Alignment: CaseIterable, Sendable {
        case left, centerX, right, top, centerY, bottom
    }

    /// The selection as things to arrange: a fully selected group moves as one.
    private var selectedUnits: [[PhotoLayer]] {
        units(selectedLayers).flatMap { unit -> [[PhotoLayer]] in
            guard let group = unit.first?.group, Set(document.members(of: group).map(\.id)).isSubset(of: selectedIDs) else {
                return unit.map { [$0] }
            }
            return [unit]
        }
    }

    /// Lines the selection up with each other, or with the photo when there's only one thing selected.
    public func align(_ alignment: Alignment) {
        let units = selectedUnits.filter { !$0.contains { document.isLocked($0) } }
        guard !units.isEmpty else { return }
        let target = units.count == 1 ? document.cropRect : bounds(of: units.flatMap { $0 })
        var moves: [UUID: CGPoint] = [:]
        for unit in units {
            let box = bounds(of: unit)
            let delta: CGPoint = switch alignment {
            case .left: CGPoint(x: target.minX - box.minX, y: 0)
            case .centerX: CGPoint(x: target.midX - box.midX, y: 0)
            case .right: CGPoint(x: target.maxX - box.maxX, y: 0)
            case .top: CGPoint(x: 0, y: target.minY - box.minY)
            case .centerY: CGPoint(x: 0, y: target.midY - box.midY)
            case .bottom: CGPoint(x: 0, y: target.maxY - box.maxY)
            }
            for layer in unit { moves[layer.id] = delta }
        }
        update { document in
            for index in document.layers.indices {
                if let delta = moves[document.layers[index].id] { document.layers[index].offset(by: delta) }
            }
        }
    }

    /// Spaces three or more things evenly between the outermost two.
    public func distribute(horizontally: Bool) {
        let units = selectedUnits.filter { !$0.contains { document.isLocked($0) } }
        guard units.count >= 3 else { return }
        let boxes = units.map { bounds(of: $0) }
        let order = units.indices.sorted { horizontally ? boxes[$0].midX < boxes[$1].midX : boxes[$0].midY < boxes[$1].midY }
        let first = boxes[order.first!], last = boxes[order.last!]
        let total = order.reduce(0) { $0 + (horizontally ? boxes[$1].width : boxes[$1].height) }
        let span = horizontally ? last.maxX - first.minX : last.maxY - first.minY
        let gap = (span - total) / CGFloat(order.count - 1)
        var cursor = horizontally ? first.minX : first.minY
        var moves: [UUID: CGPoint] = [:]
        for index in order {
            let box = boxes[index]
            let delta = horizontally ? CGPoint(x: cursor - box.minX, y: 0) : CGPoint(x: 0, y: cursor - box.minY)
            for layer in units[index] { moves[layer.id] = delta }
            cursor += (horizontally ? box.width : box.height) + gap
        }
        update { document in
            for index in document.layers.indices {
                if let delta = moves[document.layers[index].id] { document.layers[index].offset(by: delta) }
            }
        }
    }

    // MARK: Copy and paste layers

    struct LayerClip: Codable {
        var layers: [PhotoLayer]
        var groups: [PhotoGroup]
        var assets: [String: Data]
    }

    public static let layersPasteboardType = NSPasteboard.PasteboardType("com.pocket.photo-editor.layers")

    /// Puts the selected layers on the clipboard (with a PNG of them for other apps).
    @discardableResult
    public func copySelectedLayers(to board: NSPasteboard = .general) -> Bool {
        let layers = selectedLayers
        guard !layers.isEmpty else { return false }
        let groupIDs = Set(layers.compactMap(\.group))
        let clip = LayerClip(layers: layers, groups: document.allGroups.filter { groupIDs.contains($0.id) },
                             assets: assetData.filter { name, _ in layers.contains { $0.asset == name } })
        guard let data = try? JSONEncoder().encode(clip) else { return false }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(data, forType: Self.layersPasteboardType)
        board.writeObjects([item])
        return true
    }

    /// Pastes layers copied from Photo Editor: in place, or a little offset when they'd land on themselves.
    @discardableResult
    public func pasteLayers(from board: NSPasteboard = .general) -> Bool {
        guard let data = board.data(forType: Self.layersPasteboardType),
              let clip = try? JSONDecoder().decode(LayerClip.self, from: data), !clip.layers.isEmpty else { return false }
        for (name, data) in clip.assets where assets[name] == nil { addAsset(name, data: data) }
        let overlaps = clip.layers.contains { layer in document.layers.contains { $0.id == layer.id } }
        let step = overlaps ? max(8, scaleSide * 0.03) : 0
        var groupMap: [UUID: PhotoGroup] = [:]
        for group in clip.groups {
            var copy = group
            copy.id = UUID()
            groupMap[group.id] = copy
        }
        let layers = clip.layers.map { original -> PhotoLayer in
            var layer = original
            layer.id = UUID()
            layer.locked = false
            layer.group = original.group.flatMap { groupMap[$0]?.id }
            layer.offset(by: CGPoint(x: step, y: step))
            return layer
        }
        update { document in
            document.groups = (document.groups ?? []) + groupMap.values
            document.layers.append(contentsOf: layers)
            document.normalizeGroups()
        }
        selectedIDs = Set(layers.map(\.id))
        return true
    }

    /// A new layer in the middle of what's visible of the photo.
    public func newLayer(_ kind: PhotoLayer.Kind, at point: CGPoint? = nil) -> PhotoLayer {
        let crop = document.cropRect
        let center = point ?? CGPoint(x: crop.midX, y: crop.midY)
        let side = min(crop.width, crop.height)
        var layer = PhotoLayer(kind: kind)
        switch kind {
        case .text:
            layer.text = textStyle
            if layer.text.content.isEmpty { layer.text.content = "Text" }
            layer.center = center
        case .rectangle, .ellipse:
            layer.shape = shapeStyle
            let size = side * 0.25
            layer.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size * (kind == .rectangle ? 0.7 : 1))
        case .arrow, .line:
            layer.line = lineStyle
            let length = side * 0.15
            layer.start = CGPoint(x: center.x - length, y: center.y + length * 0.6)
            layer.end = CGPoint(x: center.x + length, y: center.y - length * 0.6)
        case .redact, .pixelate, .highlight:
            layer.shape.fill = kind == .redact ? redactColor : highlightColor
            layer.shape.stroke = nil
            layer.pixelSize = kind == .pixelate ? pixelSize : nil
            let width = side * 0.3, height = side * (kind == .highlight ? 0.08 : 0.12)
            layer.frame = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        case .drawing, .image:
            break
        }
        return layer
    }

    // MARK: Pictures as layers

    private func addAsset(_ name: String, data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return }
        assets[name] = image
        assetData[name] = data
    }

    /// Adds a picture as a layer over the middle of the photo, half its size at most.
    public func addImageLayer(data: Data, name: String = "Image") throws {
        let asset = UUID().uuidString
        addAsset(asset, data: data)
        guard let image = assets[asset] else {
            // Vector or unusual files: draw them once through AppKit.
            guard let picture = NSImage(data: data), let tiff = picture.tiffRepresentation else {
                throw PhotoError("That file isn’t a picture Pocket can add.")
            }
            addAsset(asset, data: tiff)
            guard assets[asset] != nil else { throw PhotoError("That file isn’t a picture Pocket can add.") }
            try addImageLayer(asset: asset, name: name)
            return
        }
        _ = image
        try addImageLayer(asset: asset, name: name)
    }

    private func addImageLayer(asset: String, name: String) throws {
        guard let image = assets[asset] else { return }
        let crop = document.cropRect
        let size = CGSize(width: image.width, height: image.height)
        let scale = min(1, crop.width * 0.5 / size.width, crop.height * 0.5 / size.height)
        var layer = PhotoLayer(kind: .image, name: name)
        layer.asset = asset
        layer.frame = CGRect(x: crop.midX - size.width * scale / 2, y: crop.midY - size.height * scale / 2,
                             width: size.width * scale, height: size.height * scale)
        addLayer(layer)
        tool = .select
    }

    // MARK: Background removal

    /// Set by the panels: asks for a picture layer's background (or the photo's subject, with nil) to be cut out.
    public var onRequestBackgroundRemoval: (UUID?) -> Void = { _ in }

    /// Cuts the background out of a picture layer, keeping its place and size. One undo step.
    public func removeBackground(of id: UUID) async throws {
        guard let layer = layer(id), layer.kind == .image, let asset = layer.asset, let image = assets[asset] else { return }
        let (cut, data) = try await Task.detached(priority: .userInitiated) { () -> (CGImage, Data) in
            let result = try BackgroundRemover.remove(from: image)
            return (result.image, try PhotoComposer.encode(result.image, as: .png, quality: 1))
        }.value
        let name = UUID().uuidString
        assets[name] = cut
        assetData[name] = data
        updateLayer(id) { $0.asset = name }
    }

    /// Copies the photo's subject (as it looks now: turned, adjusted, filtered) onto a layer of its own,
    /// right over the photo, so what's behind it can be changed.
    public func liftSubject() async throws {
        let document = document, source = source
        // Where the photo is now: turning it while this runs mustn't stretch the subject.
        let bounds = document.orientedBounds
        let (image, data) = try await Task.detached(priority: .userInitiated) { () -> (CGImage, Data) in
            guard let photo = PhotoPipeline.render(PhotoPipeline.process(source.full, document), colorSpace: source.colorSpace) else {
                throw PhotoError("The photo couldn’t be rendered.")
            }
            let result = try BackgroundRemover.remove(from: photo)
            guard result.method == .subject else { throw PhotoError("macOS didn’t find a subject in this photo.") }
            return (result.image, try PhotoComposer.encode(result.image, as: .png, quality: 1))
        }.value
        guard self.document.geometry.quarterTurns == document.geometry.quarterTurns else { return }
        let name = UUID().uuidString
        assets[name] = image
        assetData[name] = data
        var layer = PhotoLayer(kind: .image, name: "Subject")
        layer.asset = name
        layer.frame = bounds
        selectedIDs = []
        addLayer(layer)
    }

    // MARK: Compare

    /// The photo turned and cropped as it is, but without adjustments or a filter.
    private func renderOriginal() {
        var key = document.geometry
        key.crop = nil
        guard key != originalKey || originalPreview == nil else { return }
        originalKey = key
        var plain = document
        plain.adjust = Adjustments()
        plain.filter = .original
        let proxy = proxy, space = source.colorSpace
        renderQueue.async { [weak self] in
            let image = PhotoPipeline.render(PhotoPipeline.process(proxy, plain), colorSpace: space)
            DispatchQueue.main.async { self?.originalPreview = image }
        }
    }

    // MARK: Crop and turn

    /// The chosen crop ratio, turned when `cropPortrait` is on.
    public var cropRatio: CGFloat? {
        guard let ratio = cropAspect.ratio(oriented: document.orientedSize) else { return nil }
        return cropPortrait && cropAspect != .original && cropAspect != .square ? 1 / ratio : ratio
    }

    /// Esc in Crop: back to how it was when Crop was opened.
    public func cancelCrop() {
        if let entry = cropEntry, entry.geometry != document.geometry {
            update { document in
                document.geometry = entry.geometry
                document.layers = entry.layers
            }
        }
        tool = .select
    }

    public func toggleCropOrientation() {
        cropPortrait.toggle()
        if cropAspect != .free { setCropAspect(cropAspect) }
    }

    public func setCrop(_ rect: CGRect?, coalesce key: String? = nil) {
        update(coalesce: key) { document in
            let bounds = document.orientedBounds
            guard let rect else {
                document.geometry.crop = nil
                return
            }
            let clamped = rect.intersection(bounds)
            document.geometry.crop = clamped.equalTo(bounds) ? nil : clamped
        }
    }

    public func setCropAspect(_ aspect: CropAspect) {
        cropAspect = aspect
        guard let ratio = cropRatio else { return }
        let current = document.cropRect
        update { $0.geometry.crop = $0.crop(ratio: ratio, around: CGPoint(x: current.midX, y: current.midY)) }
        if aspect == .original, document.cropRect.equalTo(document.orientedBounds) { setCrop(nil) }
    }

    public func turn(clockwise: Bool) {
        update { $0.turn(clockwise: clockwise) }
        // A ratio picked for the old way round now applies the other way.
        if cropAspect != .free, cropAspect != .original { cropAspect = .free }
        fit()
    }

    public func flip(horizontal: Bool) { update { $0.flip(horizontal: horizontal) } }

    /// Undoes every turn, flip, warp and the crop, carrying the layers back with the photo.
    public func resetGeometry() {
        update { document in
            if document.geometry.flipH { document.flip(horizontal: true) }
            if document.geometry.flipV { document.flip(horizontal: false) }
            while document.geometry.quarterTurns != 0 { document.turn(clockwise: false) }
            document.geometry.straighten = 0
            document.geometry.perspectiveV = 0
            document.geometry.perspectiveH = 0
            document.geometry.crop = nil
        }
        cropAspect = .free
        fit()
    }

    // MARK: Export and thumbnails

    /// The finished picture at full size (or `size`), made off the main thread.
    public func renderOutput(size: CGSize? = nil, background: CGColor? = nil) async throws -> CGImage {
        let document = document, source = source, assets = assets
        return try await Task.detached(priority: .userInitiated) {
            try PhotoComposer.render(document, source: source, assets: { assets[$0] }, size: size, background: background)
        }.value
    }

    /// A small picture of the result from the preview, for the projects list.
    public func smallPicture(maxSide: CGFloat = 360) -> CGImage? {
        let output = document.outputSize
        let scale = min(1, maxSide / max(output.width, output.height))
        let width = max(1, Int(output.width * scale)), height = max(1, Int(output.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let photoRect = document.orientedBounds.applying(document.orientedToOutput)
        let assets = assets
        PhotoComposer.drawOutput(document, photo: preview, photoRect: photoRect, in: context, assets: { assets[$0] })
        return context.makeImage()
    }
}

extension PhotoLayer {
    /// Moves the layer by `delta` oriented pixels.
    public mutating func offset(by delta: CGPoint) {
        switch kind {
        case .rectangle, .ellipse, .image, .redact, .pixelate, .highlight:
            frame = frame.offsetBy(dx: delta.x, dy: delta.y)
        case .text:
            center = CGPoint(x: center.x + delta.x, y: center.y + delta.y)
        case .arrow, .line:
            start = CGPoint(x: start.x + delta.x, y: start.y + delta.y)
            end = CGPoint(x: end.x + delta.x, y: end.y + delta.y)
        case .drawing:
            for index in strokes.indices {
                strokes[index].points = strokes[index].points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
            }
        }
    }

    /// The name shown in the layers list: a text layer that was never renamed shows its words.
    public var displayName: String {
        guard kind == .text, name == Kind.text.title else { return name }
        let first = text.content.split(separator: "\n").first.map(String.init) ?? ""
        return first.isEmpty ? name : first
    }
}

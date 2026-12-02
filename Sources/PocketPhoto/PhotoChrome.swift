import AppKit
import PocketCore
import PocketSketch
import SwiftUI
import UniformTypeIdentifiers

/// UI-only state shared by the panels.
@MainActor
public final class PhotoChromeState: ObservableObject {
    @Published public var showingExport = false
    @Published public var showingShortcuts = false
    /// A short note that fades (Saved, Copied).
    @Published public var toast: String?

    public init() {}

    /// Cuts out a picture layer's background, or the photo's subject with nil, telling how it went.
    public func removeBackground(_ editor: PhotoEditor, layer: UUID?) {
        toast = layer == nil ? "Finding the subject…" : "Removing the background…"
        Task {
            do {
                if let layer { try await editor.removeBackground(of: layer) } else { try await editor.liftSubject() }
                flash(layer == nil ? "Subject is on its own layer" : "Background removed")
            } catch {
                flash(error.localizedDescription)
            }
        }
    }

    public func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }
}

/// What the panels ask the window to do.
public struct PhotoActions {
    public var open: () -> Void
    public var paste: () -> Void
    public var addImage: () -> Void
    public var openProject: (UUID) -> Void
    public var projects: () -> [PhotoProjectInfo]
    /// Offers to save `data` (a save panel), suggesting a name and type.
    public var save: (Data, String, UTType) -> Void
    public var saveProject: () -> Void
    public var close: () -> Void

    public init(open: @escaping () -> Void, paste: @escaping () -> Void, addImage: @escaping () -> Void,
                openProject: @escaping (UUID) -> Void, projects: @escaping () -> [PhotoProjectInfo],
                save: @escaping (Data, String, UTType) -> Void, saveProject: @escaping () -> Void, close: @escaping () -> Void) {
        self.open = open
        self.paste = paste
        self.addImage = addImage
        self.openProject = openProject
        self.projects = projects
        self.save = save
        self.saveProject = saveProject
        self.close = close
    }
}

struct PhotoCanvasHost: NSViewRepresentable {
    let canvas: PhotoCanvasView
    func makeNSView(context: Context) -> PhotoCanvasView { canvas }
    func updateNSView(_ view: PhotoCanvasView, context: Context) {}
}

/// Measurements of the floating panels.
enum PhotoMetrics {
    static let titleBarHeight: CGFloat = 32
    static let trafficLightsWidth: CGFloat = 78
    static let railButton: CGFloat = 34
    static let inspectorWidth: CGFloat = 288
    static let panelRadius: CGFloat = 18
    static let margin: CGFloat = 12
    /// Where the rail and inspector start, below the title-bar row.
    static let panelTop: CGFloat = 42
}

/// The canvas with the tool rail, inspector, top bar and zoom floating over it.
public struct PhotoChrome: View {
    @ObservedObject var editor: PhotoEditor
    @ObservedObject var chrome: PhotoChromeState
    let canvas: PhotoCanvasView
    let actions: PhotoActions

    /// Smallest window everything fits in.
    public static let minimumSize = CGSize(width: 760, height: 560)

    public init(editor: PhotoEditor, chrome: PhotoChromeState, canvas: PhotoCanvasView, actions: PhotoActions) {
        self.editor = editor
        self.chrome = chrome
        self.canvas = canvas
        self.actions = actions
    }

    public var body: some View {
        ZStack {
            PhotoCanvasHost(canvas: canvas).ignoresSafeArea()
            // Each panel is pinned to its own edge of the window, so none can push another off screen.
            PhotoTopBar(editor: editor, chrome: chrome, actions: actions)
                .padding(.leading, PhotoMetrics.trafficLightsWidth)
                .padding(.trailing, PhotoMetrics.margin)
                .frame(height: PhotoMetrics.titleBarHeight)
                .background(PhotoWindowDragArea())
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
            if !editor.panelsHidden {
            ToolRail(editor: editor, actions: actions)
                .padding(.leading, PhotoMetrics.margin)
                .padding(.top, PhotoMetrics.panelTop)
                .padding(.bottom, PhotoMetrics.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea(.container, edges: .top)
            Inspector(editor: editor, actions: actions)
                .padding(.trailing, PhotoMetrics.margin)
                .padding(.top, PhotoMetrics.panelTop)
                .padding(.bottom, PhotoMetrics.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .ignoresSafeArea(.container, edges: .top)
            ZoomBar(editor: editor)
                .padding(.bottom, 14)
                .padding(.leading, 70)
                .padding(.trailing, PhotoMetrics.inspectorWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            if let toast = chrome.toast {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .pocketGlass(in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 52)
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.2), value: chrome.toast)
        .animation(.snappy(duration: 0.2), value: editor.panelsHidden)
        .sheet(isPresented: $chrome.showingExport) {
            ExportSheet(editor: editor, chrome: chrome, actions: actions)
        }
        .sheet(isPresented: $chrome.showingShortcuts) { PhotoShortcutsSheet() }
        .onAppear {
            let chrome = chrome, editor = editor
            editor.onRequestBackgroundRemoval = { [weak chrome, weak editor] id in
                guard let chrome, let editor else { return }
                chrome.removeBackground(editor, layer: id)
            }
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    }
}

/// Lets the title-bar row move the window without stealing clicks from its buttons.
struct PhotoWindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

// MARK: - Top bar

struct PhotoTopBar: View {
    @ObservedObject var editor: PhotoEditor
    @ObservedObject var chrome: PhotoChromeState
    let actions: PhotoActions

    var body: some View {
        HStack(spacing: 8) {
            photoMenu
            Text(editor.status)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help("Undo (⌘Z)")
                    .disabled(!editor.canUndo)
                Button { editor.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help("Redo (⇧⌘Z)")
                    .disabled(!editor.canRedo)
            }
            .id(editor.revision)
            Button { chrome.showingShortcuts = true } label: { Image(systemName: "keyboard") }
                .help("Keyboard shortcuts")
            Button { chrome.showingExport = true } label: {
                Label("Export", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.glassProminent)
            .help("Export (⌘E)")
        }
        .buttonStyle(.glass)
        .controlSize(.regular)
    }

    private var photoMenu: some View {
        Menu {
            Button("Open Photo…") { actions.open() }
            Button("Paste Photo") { actions.paste() }
            let recent = actions.projects().filter { $0.id != editor.projectID }.prefix(8)
            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(Array(recent)) { project in
                        Button(project.name) { actions.openProject(project.id) }
                    }
                }
            }
            Divider()
            Button("Add Image Layer…") { actions.addImage() }
            Button("Lift Subject to a Layer") { editor.onRequestBackgroundRemoval(nil) }
            Button("Save Project") { actions.saveProject() }
            Divider()
            Button("Close Photo") { actions.close() }
        } label: {
            Text(editor.name).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.button)
        .frame(minWidth: 60, maxWidth: 200, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Tool rail

struct ToolRail: View {
    @ObservedObject var editor: PhotoEditor
    let actions: PhotoActions

    var body: some View {
        // Full-size buttons when the window is tall enough, smaller ones when it isn't, and scrolling last.
        ViewThatFits(in: .vertical) {
            rail(button: PhotoMetrics.railButton, gap: 5)
            rail(button: 28, gap: 3)
            ScrollView { rail(button: 28, gap: 3) }.scrollIndicators(.never)
        }
        .pocketGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
    }

    private func rail(button size: CGFloat, gap: CGFloat) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(PhotoTool.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Divider().frame(width: 22).padding(.vertical, gap)
                }
                ForEach(group) { tool in
                    if PhotoTool.marks.contains(tool) { marksMenu(size) } else { button(tool, size) }
                }
            }
            Divider().frame(width: 22).padding(.vertical, gap)
            Button(action: actions.addImage) {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 15))
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Add image layer")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    /// Redact, pixelate and highlight on one button: click for the last one used, hold or open the menu for
    /// the others.
    @AppStorage("photoLastMark") private var lastMark = PhotoTool.redact.rawValue

    private func marksMenu(_ size: CGFloat) -> some View {
        let current = PhotoTool.marks.first { $0 == editor.tool } ?? PhotoTool(rawValue: lastMark) ?? .redact
        let active = PhotoTool.marks.contains(editor.tool)
        return Menu {
            ForEach(PhotoTool.marks) { tool in
                Button { lastMark = tool.rawValue; editor.tool = tool } label: {
                    Label("\(tool.title) (\(tool.key?.uppercased() ?? ""))", systemImage: tool.symbol)
                }
            }
        } label: {
            Image(systemName: current.symbol).font(.system(size: 15))
        } primaryAction: {
            editor.tool = current
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .background(active ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .foregroundStyle(active ? Color.accentColor : .primary)
        .help("Redact (X), Pixelate (P), Highlight (H)")
        .accessibilityLabel("Redact, pixelate or highlight")
        .onChange(of: editor.tool) { if PhotoTool.marks.contains(editor.tool) { lastMark = editor.tool.rawValue } }
    }

    private func button(_ tool: PhotoTool, _ size: CGFloat) -> some View {
        let active = editor.tool == tool
        return Button { editor.tool = tool } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 15))
                .frame(width: size, height: size)
                .background(active ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(active ? Color.accentColor : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tool.key.map { "\(tool.title) (\($0.uppercased()))" } ?? tool.title)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Zoom

struct ZoomBar: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        HStack(spacing: 2) {
            icon("minus", "Zoom out (⌘−)") { editor.zoomOut() }
            ForEach([0.25, 0.5, 1, 2], id: \.self) { level in
                Button { editor.setZoom(level) } label: {
                    Text("\(Int(level * 100))%")
                        .font(.system(size: 12, weight: abs(editor.zoom - level) < 0.001 ? .semibold : .regular))
                        .foregroundStyle(abs(editor.zoom - level) < 0.001 ? .primary : .secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(level == 1 ? "Actual size (⌘1)" : "Zoom to \(Int(level * 100))%")
            }
            icon("plus", "Zoom in (⌘+)") { editor.zoomIn() }
            icon("arrow.up.left.and.arrow.down.right", "Fit to window (⌘0)") { editor.fit() }
            Divider().frame(height: 16)
            // Press and hold to see the photo without adjustments (or hold \).
            Image(systemName: "square.split.2x1")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(editor.comparing ? Color.accentColor : .primary)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !editor.comparing { editor.comparing = true } }
                    .onEnded { _ in editor.comparing = false })
                .help("Hold to compare with the original (\\)")
                .accessibilityLabel("Compare with the original")
            Text("\(Int((editor.zoom * 100).rounded()))%")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 44)
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .pocketGlass(in: Capsule())
    }

    private func icon(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Inspector

struct Inspector: View {
    @ObservedObject var editor: PhotoEditor
    let actions: PhotoActions
    @State private var contentHeight: CGFloat = 0

    /// A selection takes over the panel, except in the photo's own panels.
    private var showsSelection: Bool {
        !editor.selectedIDs.isEmpty && ![.crop, .adjust, .filters, .frame, .layers, .eraser].contains(editor.tool)
    }

    private var several: Bool { editor.selectedIDs.count > 1 }

    private var title: String {
        if showsSelection {
            if several { return editor.selectedGroup?.name ?? "\(editor.selectedIDs.count) Layers" }
            if let layer = editor.selectedLayer { return layer.displayName }
        }
        if editor.tool == .select { return "Layers" }
        return editor.tool.title
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                headerAccessory
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider().opacity(0.6)
            panel
                .padding(16)
                .frame(width: PhotoMetrics.inspectorWidth, alignment: .leading)
        }
        .frame(width: PhotoMetrics.inspectorWidth, alignment: .leading)
        // As tall as its content, and scrolling once the window is shorter than that.
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollIndicators(.automatic)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: PhotoMetrics.inspectorWidth)
        .frame(maxHeight: contentHeight > 0 ? contentHeight : .infinity)
        .pocketGlass(in: RoundedRectangle(cornerRadius: PhotoMetrics.panelRadius, style: .continuous))
        .clipShape(.rect(cornerRadius: PhotoMetrics.panelRadius, style: .continuous))
    }

    @ViewBuilder private var headerAccessory: some View {
        if showsSelection {
            if several {
                Text(editor.selectedGroup == nil ? "Selection" : "Group").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if let layer = editor.selectedLayer {
                Text(layer.kind.title).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        } else if editor.tool == .adjust {
            Button("Reset All") { editor.update { $0.adjust = Adjustments() } }
                .controlSize(.small)
                .disabled(editor.document.adjust.isNeutral)
        }
    }

    @ViewBuilder private var panel: some View {
        if showsSelection, several {
            SelectionPanel(editor: editor)
        } else if showsSelection, let layer = editor.selectedLayer {
            LayerPanel(editor: editor, layer: layer)
        } else {
            switch editor.tool {
            case .select, .layers: LayersPanel(editor: editor, actions: actions)
            case .crop: CropPanel(editor: editor)
            case .adjust: AdjustPanel(editor: editor)
            case .filters: FiltersPanel(editor: editor)
            case .frame: FramePanel(editor: editor)
            case .text: TextStylePanel(style: $editor.textStyle, editor: editor, showsContent: false, focus: 0)
            case .rectangle, .ellipse: ShapeStylePanel(style: $editor.shapeStyle, editor: editor, rounded: editor.tool == .rectangle)
            case .arrow, .line: LineStylePanel(style: $editor.lineStyle, editor: editor, arrow: editor.tool == .arrow)
            case .redact: MarkPanel(kind: .redact, color: $editor.redactColor, size: $editor.pixelSize, editor: editor)
            case .pixelate: MarkPanel(kind: .pixelate, color: $editor.redactColor, size: $editor.pixelSize, editor: editor)
            case .highlight: MarkPanel(kind: .highlight, color: $editor.highlightColor, size: $editor.pixelSize, editor: editor)
            case .brush: BrushPanel(editor: editor)
            case .eraser: EraserPanel(editor: editor)
            }
        }
    }
}

// MARK: - Controls

/// A section title in small capitals.
struct PanelSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A labelled slider; double-click the label to reset it.
struct SliderRow: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 1
    var reset: Double = 0
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    var commit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 12))
                    .onTapGesture(count: 2) {
                        value = reset
                        commit()
                    }
                    .help("Double-click to reset")
                Spacer()
                Text(format(value))
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(value == reset ? .secondary : .primary)
            }
            Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: range) { editing in
                if !editing { commit() }
            }
            .controlSize(.small)
        }
    }
}

/// Native segmented choice.
struct Segmented<Value: Hashable>: View {
    var options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.0) { option in Text(option.1).tag(option.0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(maxWidth: .infinity)
    }
}

extension RGBA {
    var color: Color { Color(cgColor: cgColor) }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent), Double(ns.alphaComponent))
    }
}

/// A colour well, with an eyedropper that picks a colour from anywhere on screen.
struct ColorRow: View {
    var title: String
    @Binding var color: RGBA

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12))
            Spacer()
            Eyedropper { color = $0 }
            ColorPicker("", selection: Binding(get: { color.color }, set: { color = RGBA($0) }), supportsOpacity: true)
                .labelsHidden()
        }
    }
}

/// Samples a colour from the screen (the photo itself, or anything else).
struct Eyedropper: View {
    var pick: (RGBA) -> Void

    var body: some View {
        Button {
            ScreenColorSampler.pick { picked in
                guard let picked, let color = picked.usingColorSpace(.sRGB) else { return }
                pick(RGBA(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent), Double(color.alphaComponent)))
            }
        } label: {
            Image(systemName: "eyedropper").font(.system(size: 11)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Pick a colour from the screen")
    }
}

/// A colour that can be switched off (a shape's fill, text's background).
struct OptionalColorRow: View {
    var title: String
    @Binding var color: RGBA?
    var fallback: RGBA

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { color != nil }, set: { color = $0 ? fallback : nil }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            Spacer()
            if color != nil {
                Eyedropper { color = $0 }
                ColorPicker("", selection: Binding(get: { (color ?? fallback).color }, set: { color = RGBA($0) }), supportsOpacity: true)
                    .labelsHidden()
            }
        }
        .frame(height: 22)
    }
}

/// A row of quiet icon buttons.
struct IconButton: View {
    var symbol: String
    var help: String
    var active = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .foregroundStyle(active ? Color.accentColor : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Crop

struct CropPanel: View {
    @ObservedObject var editor: PhotoEditor

    private var geometry: Geometry { editor.document.geometry }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PanelSection(title: "Aspect Ratio") {
                if editor.cropAspect != .free, editor.cropAspect != .original, editor.cropAspect != .square {
                    Button { editor.toggleCropOrientation() } label: {
                        Label(editor.cropPortrait ? "Portrait" : "Landscape",
                              systemImage: editor.cropPortrait ? "rectangle.portrait" : "rectangle")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .help("Turn the ratio the other way")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(CropAspect.allCases, id: \.self) { aspect in
                        let active = editor.cropAspect == aspect
                        Button { editor.setCropAspect(aspect) } label: {
                            Text(aspect.rawValue)
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .background(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .foregroundStyle(active ? Color.accentColor : .primary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            PanelSection(title: "Rotate & Flip") {
                HStack(spacing: 6) {
                    IconButton(symbol: "rotate.left", help: "Rotate left 90°") { editor.turn(clockwise: false) }
                    IconButton(symbol: "rotate.right", help: "Rotate right 90°") { editor.turn(clockwise: true) }
                    IconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", help: "Flip horizontal",
                               active: geometry.flipH) { editor.flip(horizontal: true) }
                    IconButton(symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", help: "Flip vertical",
                               active: geometry.flipV) { editor.flip(horizontal: false) }
                }
                SliderRow(title: "Straighten", value: binding(\.straighten, "straighten"), range: -45...45, step: 0.5,
                          format: { String(format: $0 == $0.rounded() ? "%.0f°" : "%.1f°", $0) }, commit: editor.endCoalescing)
            }
            PanelSection(title: "Perspective") {
                SliderRow(title: "Vertical", value: binding(\.perspectiveV, "perspectiveV"), range: -100...100, commit: editor.endCoalescing)
                SliderRow(title: "Horizontal", value: binding(\.perspectiveH, "perspectiveH"), range: -100...100, commit: editor.endCoalescing)
            }
            HStack {
                Button("Reset") { editor.resetGeometry() }
                    .disabled(geometry == Geometry())
                Spacer()
                Button("Cancel") { editor.cancelCrop() }
                    .help("Put the crop back as it was (Esc)")
                Button("Done") { editor.tool = .select }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .controlSize(.regular)
        }
    }

    private func binding(_ path: WritableKeyPath<Geometry, Double>, _ key: String) -> Binding<Double> {
        Binding(get: { editor.document.geometry[keyPath: path] },
                set: { value in editor.update(coalesce: key) { $0.geometry[keyPath: path] = value } })
    }
}

// MARK: - Adjust

struct AdjustPanel: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Adjustments.groups, id: \.title) { group in
                PanelSection(title: group.title) {
                    ForEach(group.keys, id: \.self) { key in
                        SliderRow(title: key.title,
                                  value: Binding(get: { editor.document.adjust[key] },
                                                 set: { value in editor.update(coalesce: "adjust.\(key.rawValue)") { $0.adjust[key] = value } }),
                                  range: key.range, commit: editor.endCoalescing)
                    }
                }
            }
        }
    }
}

// MARK: - Filters

struct FiltersPanel: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(PhotoFilter.allCases, id: \.self) { filter in tile(filter) }
            }
            if editor.document.filter != .original {
                PanelSection(title: "Intensity") {
                    SliderRow(title: editor.document.filter.title,
                              value: Binding(get: { editor.document.filterAmount },
                                             set: { value in editor.update(coalesce: "filterAmount") { $0.filterAmount = value } }),
                              range: 0...100, reset: 100, format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                }
            }
        }
        .onAppear { editor.refreshThumbnails() }
    }

    private func tile(_ filter: PhotoFilter) -> some View {
        let active = editor.document.filter == filter
        return Button {
            editor.update {
                $0.filter = filter
                if filter != .original, $0.filterAmount == 0 { $0.filterAmount = 100 }
            }
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let image = editor.thumbnails[filter] {
                        Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.primary.opacity(0.08))
                    }
                }
                .frame(width: 74, height: 74)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 2.5)
                }
                Text(filter.title)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filter.title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Frame

struct FramePanel: View {
    @ObservedObject var editor: PhotoEditor

    private var frame: FrameStyle { editor.document.frame }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PanelSection(title: "Style") {
                Segmented(options: FrameStyle.Kind.allCases.map { ($0, $0.title) },
                          selection: Binding(get: { frame.kind }, set: { kind in editor.update { $0.frame.kind = kind } }))
            }
            if frame.kind != .none {
                PanelSection(title: "Border") {
                    SliderRow(title: "Width", value: binding(\.width, "frame.width"), range: 1...20, reset: 4,
                              format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                    ColorRow(title: "Color", color: Binding(get: { frame.color },
                                                            set: { color in editor.update(coalesce: "frame.color") { $0.frame.color = color } }))
                }
            }
            PanelSection(title: "Corners") {
                SliderRow(title: "Corner radius", value: binding(\.cornerRadius, "frame.radius"), range: 0...50,
                          format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
            }
        }
    }

    private func binding(_ path: WritableKeyPath<FrameStyle, Double>, _ key: String) -> Binding<Double> {
        Binding(get: { editor.document.frame[keyPath: path] },
                set: { value in editor.update(coalesce: key) { $0.frame[keyPath: path] = value } })
    }
}

// MARK: - Layer styles

/// Text settings, for the selected text layer or for new ones.
struct TextStylePanel: View {
    @Binding var style: TextStyle
    @ObservedObject var editor: PhotoEditor
    var showsContent: Bool
    var focus: Int
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if showsContent {
                PanelSection(title: "Text") {
                    TextEditor(text: $style.content)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(height: 64)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .focused($editing)
                }
            }
            PanelSection(title: "Font") {
                HStack(spacing: 8) {
                    Picker("", selection: $style.font) {
                        ForEach(FontFamily.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    Picker("", selection: $style.weight) {
                        ForEach(FontWeight.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                SliderRow(title: "Size", value: $style.size, range: 6...max(200, editor.scaleSide * 0.4), reset: max(12, (editor.scaleSide * 0.07).rounded()),
                          format: { "\(Int($0.rounded())) px" }, commit: editor.endCoalescing)
                HStack(spacing: 6) {
                    IconButton(symbol: "text.alignleft", help: "Align left", active: style.align == .left) { style.align = .left }
                    IconButton(symbol: "text.aligncenter", help: "Align center", active: style.align == .center) { style.align = .center }
                    IconButton(symbol: "text.alignright", help: "Align right", active: style.align == .right) { style.align = .right }
                    IconButton(symbol: "italic", help: "Italic", active: style.italic) { style.italic.toggle() }
                }
                SliderRow(title: "Letter spacing", value: Binding(get: { style.tracking ?? 0 }, set: { style.tracking = $0 == 0 ? nil : $0 }),
                          range: -20...100, format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                if style.content.contains("\n") || style.lineHeight != nil {
                    SliderRow(title: "Line height", value: Binding(get: { (style.lineHeight ?? 1) * 100 },
                                                                   set: { style.lineHeight = abs($0 - 100) < 0.5 ? nil : $0 / 100 }),
                              range: 70...300, step: 5, reset: 100, format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                }
            }
            PanelSection(title: "Color") {
                ColorRow(title: "Text", color: $style.color)
                OptionalColorRow(title: "Background", color: $style.background, fallback: RGBA(0, 0, 0, 0.6))
                OptionalColorRow(title: "Outline", color: $style.outline, fallback: .black)
                Toggle("Shadow", isOn: $style.shadow)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }
        }
    }
}

struct ShapeStylePanel: View {
    @Binding var style: ShapeStyle
    @ObservedObject var editor: PhotoEditor
    /// Rectangles can have rounded corners.
    var rounded = true

    var body: some View {
        PanelSection(title: "Style") {
            OptionalColorRow(title: "Fill", color: $style.fill, fallback: RGBA(hex: 0x7B9CFF))
            OptionalColorRow(title: "Stroke", color: $style.stroke, fallback: .red)
            if style.stroke != nil {
                SliderRow(title: "Stroke width", value: $style.strokeWidth, range: 1...max(40, editor.scaleSide * 0.05),
                          format: { "\(Int($0.rounded())) px" }, commit: editor.endCoalescing)
            }
            if rounded {
                SliderRow(title: "Corner radius", value: Binding(get: { style.cornerRadius ?? 0 }, set: { style.cornerRadius = $0 == 0 ? nil : $0 }),
                          range: 0...max(100, editor.scaleSide * 0.25), format: { "\(Int($0.rounded())) px" }, commit: editor.endCoalescing)
            }
        }
    }
}

struct LineStylePanel: View {
    @Binding var style: LineStyle
    @ObservedObject var editor: PhotoEditor
    var arrow = true

    var body: some View {
        PanelSection(title: "Style") {
            ColorRow(title: "Line color", color: $style.color)
            SliderRow(title: "Width", value: $style.width, range: 1...max(40, editor.scaleSide * 0.05),
                      format: { "\(Int($0.rounded())) px" }, commit: editor.endCoalescing)
            HStack(spacing: 16) {
                Toggle("Dashed", isOn: Binding(get: { style.dashed == true }, set: { style.dashed = $0 ? true : nil }))
                if arrow {
                    Toggle("Both ends", isOn: Binding(get: { style.doubleHead == true }, set: { style.doubleHead = $0 ? true : nil }))
                }
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
        }
    }
}

/// Redaction and highlight colours, and the pixelate block size.
struct MarkPanel: View {
    var kind: PhotoLayer.Kind
    @Binding var color: RGBA
    @Binding var size: Double
    @ObservedObject var editor: PhotoEditor

    private var note: String {
        switch kind {
        case .redact: "A solid box over whatever is under it. It's burned into the exported picture."
        case .pixelate: "Turns what's under it into blocks: the photo and any layers below. Bigger blocks hide more."
        default: "Marks what's under it like a highlighter pen: dark text stays readable."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: kind == .redact ? "Redact" : kind == .pixelate ? "Pixelate" : "Highlight") {
                if kind == .pixelate {
                    SliderRow(title: "Block size", value: $size, range: 2...max(80, editor.scaleSide * 0.1),
                              reset: max(4, (editor.scaleSide * 0.025).rounded()),
                              format: { "\(Int($0.rounded())) px" }, commit: editor.endCoalescing)
                } else {
                    ColorRow(title: "Color", color: $color)
                }
            }
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct BrushPanel: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "Brush") {
                ColorRow(title: "Brush color", color: $editor.brushColor)
                SliderRow(title: "Brush size", value: $editor.brushSize, range: 1...max(60, editor.scaleSide * 0.08),
                          format: { "\(Int($0.rounded())) px" })
            }
            Text("Strokes go into the selected drawing, or a new one.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct EraserPanel: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "Eraser") {
                SliderRow(title: "Size", value: $editor.eraserSize, range: 2...max(120, editor.scaleSide * 0.15),
                          format: { "\(Int($0.rounded())) px" })
            }
            Text("Rubs out brush strokes. The photo itself is never erased.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Selected layer

struct LayerPanel: View {
    @ObservedObject var editor: PhotoEditor
    var layer: PhotoLayer

    private func binding<Value>(_ path: WritableKeyPath<PhotoLayer, Value>, _ key: String) -> Binding<Value> {
        let id = layer.id
        return Binding(get: { (editor.document.layers.first { $0.id == id } ?? layer)[keyPath: path] },
                       set: { value in editor.updateLayer(id, coalesce: "\(key).\(id)") { $0[keyPath: path] = value } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch layer.kind {
            case .text:
                TextStylePanel(style: binding(\.text, "text"), editor: editor, showsContent: true, focus: editor.focusText)
            case .rectangle, .ellipse:
                ShapeStylePanel(style: binding(\.shape, "shape"), editor: editor, rounded: layer.kind == .rectangle)
            case .arrow, .line:
                LineStylePanel(style: binding(\.line, "line"), editor: editor, arrow: layer.kind == .arrow)
            case .drawing:
                BrushPanel(editor: editor)
            case .image:
                EmptyView()
            case .redact, .pixelate, .highlight:
                MarkPanel(kind: layer.kind,
                          color: Binding(get: { binding(\.shape.fill, "fill").wrappedValue ?? .black },
                                         set: { binding(\.shape.fill, "fill").wrappedValue = $0 }),
                          size: Binding(get: { binding(\.pixelSize, "pixelSize").wrappedValue ?? editor.pixelSize },
                                        set: { binding(\.pixelSize, "pixelSize").wrappedValue = $0 }),
                          editor: editor)
            }
            PanelSection(title: "Layer") {
                SliderRow(title: "Opacity", value: Binding(get: { binding(\.opacity, "opacity").wrappedValue * 100 },
                                                           set: { binding(\.opacity, "opacity").wrappedValue = $0 / 100 }),
                          range: 0...100, reset: 100, format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                if PhotoCanvasView.canRotate(layer.kind) {
                    SliderRow(title: "Rotation", value: binding(\.rotation, "rotation"), range: -180...180,
                              format: { "\(Int($0.rounded()))°" }, commit: editor.endCoalescing)
                }
                BlendPicker(blend: Binding(get: { binding(\.blend, "blend").wrappedValue ?? layer.effectiveBlend },
                                           set: { binding(\.blend, "blend").wrappedValue = $0 }))
            }
            PanelSection(title: "Align to Photo") { AlignButtons(editor: editor) }
            HStack(spacing: 6) {
                IconButton(symbol: "square.2.layers.3d.top.filled", help: "Bring forward (⌘])") { editor.moveLayer(layer.id, up: true) }
                IconButton(symbol: "square.2.layers.3d.bottom.filled", help: "Send backward (⌘[)") { editor.moveLayer(layer.id, up: false) }
                IconButton(symbol: "plus.square.on.square", help: "Duplicate (⌘D)") { editor.duplicate(layer.id) }
                IconButton(symbol: layer.locked ? "lock.fill" : "lock.open", help: layer.locked ? "Unlock" : "Lock",
                           active: layer.locked) { editor.toggleLocked(layer.id) }
                MoreMenu(editor: editor, layer: layer)
                IconButton(symbol: "trash", help: "Delete (⌫)") { editor.deleteLayer(layer.id) }
            }
        }
    }
}

/// Group, merge down and rasterize, for one layer.
struct MoreMenu: View {
    @ObservedObject var editor: PhotoEditor
    var layer: PhotoLayer

    var body: some View {
        Menu {
            Button("Group (⌘G)") { editor.groupSelected() }
            if layer.group != nil { Button("Ungroup (⇧⌘G)") { editor.ungroupSelected() } }
            Button("Merge Down (⌥⌘E)") { editor.mergeSelected() }
                .disabled(editor.index(of: layer.id) == 0)
            if layer.kind != .image { Button("Rasterize") { editor.rasterize(layer.id) } }
            if layer.kind == .image { Button("Remove Background") { editor.onRequestBackgroundRemoval(layer.id) } }
            Divider()
            Button("Bring to Front (⇧⌘])") { editor.moveSelection(up: true, toEnd: true) }
            Button("Send to Back (⇧⌘[)") { editor.moveSelection(up: false, toEnd: true) }
            Button("Copy Layer (⌘C)") { editor.copySelectedLayers() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13))
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("More")
    }
}

/// How a layer mixes with what's under it.
struct BlendPicker: View {
    @Binding var blend: BlendMode

    var body: some View {
        HStack {
            Text("Blend").font(.system(size: 12))
            Spacer()
            Picker("", selection: $blend) {
                ForEach(BlendMode.allCases, id: \.self) { mode in
                    if mode.startsSection { Divider() }
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
    }
}

/// Left, centre, right, top, middle, bottom: to each other, or to the photo when one thing is selected.
struct AlignButtons: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "align.horizontal.left", help: "Align left edges") { editor.align(.left) }
            IconButton(symbol: "align.horizontal.center", help: "Align horizontal centres") { editor.align(.centerX) }
            IconButton(symbol: "align.horizontal.right", help: "Align right edges") { editor.align(.right) }
            IconButton(symbol: "align.vertical.top", help: "Align top edges") { editor.align(.top) }
            IconButton(symbol: "align.vertical.center", help: "Align vertical centres") { editor.align(.centerY) }
            IconButton(symbol: "align.vertical.bottom", help: "Align bottom edges") { editor.align(.bottom) }
        }
    }
}

/// Several layers (or a group) selected: arrange, combine and fade them together.
struct SelectionPanel: View {
    @ObservedObject var editor: PhotoEditor

    var body: some View {
        let layers = editor.selectedLayers
        let group = editor.selectedGroup
        VStack(alignment: .leading, spacing: 18) {
            if let group {
                PanelSection(title: "Group") {
                    SliderRow(title: "Opacity", value: Binding(get: { (editor.document.group(group.id)?.opacity ?? 1) * 100 },
                                                               set: { value in editor.updateGroup(group.id, coalesce: "groupOpacity") { $0.opacity = value / 100 } }),
                              range: 0...100, reset: 100, format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                }
            } else {
                PanelSection(title: "Layers") {
                    SliderRow(title: "Opacity", value: Binding(get: { (layers.map(\.opacity).max() ?? 1) * 100 },
                                                               set: { value in editor.updateSelected(coalesce: "selectionOpacity") { $0.opacity = value / 100 } }),
                              range: 0...100, reset: 100, format: { "\(Int($0.rounded()))%" }, commit: editor.endCoalescing)
                    BlendPicker(blend: Binding(get: { Set(layers.map(\.effectiveBlend)).count == 1 ? layers[0].effectiveBlend : .normal },
                                               set: { mode in editor.updateSelected { $0.blend = mode } }))
                }
            }
            PanelSection(title: "Align") {
                AlignButtons(editor: editor)
                HStack(spacing: 4) {
                    IconButton(symbol: "distribute.horizontal.center", help: "Space evenly across") { editor.distribute(horizontally: true) }
                    IconButton(symbol: "distribute.vertical.center", help: "Space evenly down") { editor.distribute(horizontally: false) }
                }
                .disabled(layers.count < 3)
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    if group == nil {
                        wide("folder.badge.plus", "Group", "⌘G") { editor.groupSelected() }
                    } else {
                        wide("folder.badge.minus", "Ungroup", "⇧⌘G") { editor.ungroupSelected() }
                    }
                    wide("square.stack.3d.down.forward", "Merge", "⌥⌘E") { editor.mergeSelected() }
                }
                HStack(spacing: 6) {
                    wide("plus.square.on.square", "Duplicate", "⌘D") { editor.duplicateSelected() }
                    wide("trash", "Delete", "⌫") { editor.deleteSelected() }
                }
            }
        }
    }

    private func wide(_ symbol: String, _ title: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(title) (\(key))")
    }
}

// MARK: - Layers

struct LayersPanel: View {
    @ObservedObject var editor: PhotoEditor
    let actions: PhotoActions
    @State private var renaming: UUID?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    /// Top to bottom, as in other editors: group headers and their (unless folded) layers.
    private enum Row: Identifiable {
        case group(PhotoGroup)
        case layer(PhotoLayer, indented: Bool)
        var id: UUID {
            switch self {
            case .group(let group): group.id
            case .layer(let layer, _): layer.id
            }
        }
    }

    private var rows: [Row] {
        var rows: [Row] = []
        var shown = Set<UUID>()
        for layer in editor.document.layers.reversed() {
            if let id = layer.group, let group = editor.document.group(id) {
                if !shown.contains(id) {
                    shown.insert(id)
                    rows.append(.group(group))
                }
                if !editor.collapsedGroups.contains(id) { rows.append(.layer(layer, indented: true)) }
            } else {
                rows.append(.layer(layer, indented: false))
            }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if editor.document.layers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No layers yet")
                        .font(.system(size: 12, weight: .medium))
                    Text("Add text, shapes, arrows, drawings or another picture from the tools on the left.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(spacing: 2) {
                    ForEach(rows) { row in
                        switch row {
                        case .group(let group): groupRow(group)
                        case .layer(let layer, let indented): layerRow(layer, indented: indented)
                        }
                    }
                }
                Text("⇧ or ⌘ click to select several. Drag to reorder.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            footer
        }
    }

    /// Photoshop's bottom bar: new picture, group, merge, duplicate, delete.
    private var footer: some View {
        let none = editor.selectedIDs.isEmpty
        return HStack(spacing: 6) {
            IconButton(symbol: "photo.badge.plus", help: "Add image layer") { actions.addImage() }
            IconButton(symbol: "folder.badge.plus", help: "Group (⌘G)") { editor.groupSelected() }.disabled(none)
            IconButton(symbol: "square.stack.3d.down.forward", help: "Merge (⌥⌘E)") { editor.mergeSelected() }.disabled(none)
            IconButton(symbol: "plus.square.on.square", help: "Duplicate (⌘D)") { editor.duplicateSelected() }.disabled(none)
            IconButton(symbol: "trash", help: "Delete (⌫)") { editor.deleteSelected() }.disabled(none)
        }
    }

    private func click(_ id: UUID, group: Bool = false) {
        let flags = NSEvent.modifierFlags
        let extend = flags.contains(.shift) || flags.contains(.command)
        if group { editor.selectGroup(id, extend: extend) } else { editor.select(id, extend: extend, wholeGroup: false) }
    }

    private func groupRow(_ group: PhotoGroup) -> some View {
        let members = Set(editor.document.members(of: group.id).map(\.id))
        let selected = !members.isEmpty && members.isSubset(of: editor.selectedIDs)
        let collapsed = editor.collapsedGroups.contains(group.id)
        return HStack(spacing: 6) {
            Button { editor.toggleCollapsed(group.id) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 12, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Image(systemName: "folder").font(.system(size: 12)).frame(width: 18).foregroundStyle(.secondary)
            name(group.id, current: group.name, dim: !group.visible) { editor.renameGroup(group.id, to: $0) }
            Spacer(minLength: 4)
            small(group.locked ? "lock.fill" : "lock.open", group.locked ? "Unlock group" : "Lock group", dim: !group.locked) {
                editor.updateGroup(group.id) { $0.locked.toggle() }
            }
            small(group.visible ? "eye" : "eye.slash", group.visible ? "Hide group" : "Show group", dim: group.visible) {
                editor.updateGroup(group.id) { $0.visible.toggle() }
            }
        }
        .padding(.leading, 2)
        .padding(.trailing, 8)
        .frame(height: 30)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { click(group.id, group: true) }
        .contextMenu {
            Button("Rename") { startRename(group.id, group.name) }
            Button("Ungroup") { editor.selectGroup(group.id); editor.ungroupSelected() }
            Button("Duplicate Group") { editor.selectGroup(group.id); editor.duplicateSelected() }
            Button("Merge Group") { editor.selectGroup(group.id); editor.mergeSelected() }
            Divider()
            Button("Delete Group", role: .destructive) { editor.deleteGroup(group.id) }
        }
    }

    private func layerRow(_ layer: PhotoLayer, indented: Bool) -> some View {
        let selected = editor.selectedIDs.contains(layer.id)
        return HStack(spacing: 8) {
            Image(systemName: layer.kind.symbol)
                .font(.system(size: 12))
                .frame(width: 18)
                .foregroundStyle(.secondary)
            name(layer.id, current: layer.displayName, dim: !layer.visible) { editor.rename(layer.id, to: $0) }
            if layer.effectiveBlend != .normal, layer.kind != .highlight {
                Text(layer.effectiveBlend.title).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 4)
            small(layer.locked ? "lock.fill" : "lock.open", layer.locked ? "Unlock" : "Lock", dim: !layer.locked) {
                editor.toggleLocked(layer.id)
            }
            small(layer.visible ? "eye" : "eye.slash", layer.visible ? "Hide (⌥-click: show only this)" : "Show", dim: layer.visible) {
                if NSEvent.modifierFlags.contains(.option) { editor.showOnly(layer.id) } else { editor.toggleVisible(layer.id) }
            }
        }
        .padding(.leading, indented ? 26 : 8)
        .padding(.trailing, 8)
        .frame(height: 30)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { click(layer.id) }
        .contextMenu {
            Button("Rename") { startRename(layer.id, layer.displayName) }
            Button("Duplicate") { editor.duplicate(layer.id) }
            Button("Group") { if !selected { editor.selection = layer.id }; editor.groupSelected() }
            if layer.group != nil { Button("Ungroup") { editor.selection = layer.id; editor.ungroupSelected() } }
            Button("Merge Down") { editor.selection = layer.id; editor.mergeSelected() }
            if layer.kind != .image { Button("Rasterize") { editor.rasterize(layer.id) } }
            Divider()
            Button("Bring Forward") { editor.moveLayer(layer.id, up: true) }
            Button("Send Backward") { editor.moveLayer(layer.id, up: false) }
            Divider()
            Button("Delete", role: .destructive) { editor.deleteLayer(layer.id) }
        }
        .draggable(layer.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let moved = items.first.flatMap(UUID.init(uuidString:)), moved != layer.id,
                  let target = editor.index(of: layer.id), let from = editor.index(of: moved) else { return false }
            // Dropped on a row: it takes that row's place in the stack (`reorderLayer` counts without it).
            _ = from
            editor.reorderLayer(moved, to: target)
            return true
        }
    }

    @ViewBuilder private func name(_ id: UUID, current: String, dim: Bool, commit: @escaping (String) -> Void) -> some View {
        if renaming == id {
            TextField("Name", text: $newName)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($nameFocused)
                .onSubmit { finishRename(commit) }
                .onExitCommand { renaming = nil }
                .onChange(of: nameFocused) { if !nameFocused { finishRename(commit) } }
        } else {
            Text(current)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(dim ? .secondary : .primary)
                .onTapGesture(count: 2) { startRename(id, current) }
                .onTapGesture { click(id, group: editor.document.group(id) != nil) }
                .help("Double-click to rename")
        }
    }

    private func small(_ symbol: String, _ help: String, dim: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .frame(width: 22, height: 22)
                .foregroundStyle(dim ? .tertiary : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func startRename(_ id: UUID, _ current: String) {
        newName = current
        renaming = id
        nameFocused = true
    }

    private func finishRename(_ commit: (String) -> Void) {
        guard renaming != nil else { return }
        commit(newName)
        renaming = nil
    }
}

// MARK: - Export

struct ExportSheet: View {
    @ObservedObject var editor: PhotoEditor
    @ObservedObject var chrome: PhotoChromeState
    let actions: PhotoActions
    @Environment(\.dismiss) private var dismiss

    @AppStorage("photoExportFormat") private var formatName = ""
    @AppStorage("photoExportQuality") private var quality = 90.0
    @State private var width = 0.0
    @State private var height = 0.0
    @State private var locked = true
    @State private var estimate: String?
    @State private var busy = false
    @State private var error: String?
    @State private var estimateTask: Task<Void, Never>?
    @State private var cached: (size: CGSize, opaque: Bool, image: CGImage)?

    private var format: PhotoExportFormat {
        PhotoExportFormat(rawValue: formatName).flatMap { $0.isWritable ? $0 : nil }
            ?? PhotoExportFormat.defaultFor(sourceData: editor.source.data)
    }

    private var output: CGSize { editor.document.outputSize }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Export Image").font(.system(size: 15, weight: .semibold))
            PanelSection(title: "Format") {
                Picker("", selection: Binding(get: { format }, set: { formatName = $0.rawValue })) {
                    ForEach(PhotoExportFormat.allCases) { option in
                        Text(option.title).tag(option).disabled(!option.isWritable)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if format.isLossy {
                    SliderRow(title: "Quality", value: $quality, range: 1...100, reset: 90, format: { "\(Int($0))%" })
                }
                if !format.keepsTransparency {
                    Text("JPEG has no transparency; see-through parts become white.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            PanelSection(title: "Size") {
                HStack(spacing: 8) {
                    dimension("Width", $width) { value in if locked { height = (value * output.height / output.width).rounded() } }
                    Button { locked.toggle() } label: {
                        Image(systemName: locked ? "lock.fill" : "lock.open").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(locked ? "Unlock aspect ratio" : "Lock aspect ratio")
                    dimension("Height", $height) { value in if locked { width = (value * output.width / output.height).rounded() } }
                }
                HStack(spacing: 6) {
                    ForEach([0.25, 0.5, 1.0], id: \.self) { scale in
                        Button("\(scale == 1 ? "Full size" : "\(Int(scale * 100))%")") {
                            width = (output.width * scale).rounded()
                            height = (output.height * scale).rounded()
                        }
                        .controlSize(.small)
                    }
                }
            }
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(busy ? "Working…" : estimate ?? "Estimating size…")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Copy") { copy() }
                    .disabled(busy)
                Button("Save…") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(busy || width < 1 || height < 1)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear {
            width = output.width
            height = output.height
            scheduleEstimate()
        }
        .onChange(of: formatName) { scheduleEstimate() }
        .onChange(of: quality) { scheduleEstimate() }
        .onChange(of: width) { scheduleEstimate() }
        .onChange(of: height) { scheduleEstimate() }
    }

    private func dimension(_ title: String, _ value: Binding<Double>, changed: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            TextField(title, value: Binding(get: { value.wrappedValue }, set: { new in
                let clamped = min(max(1, new.rounded()), 30000)
                value.wrappedValue = clamped
                changed(clamped)
            }), format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            Text("px").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var targetSize: CGSize { CGSize(width: max(1, width), height: max(1, height)) }

    private func image() async throws -> CGImage {
        let opaque = !format.keepsTransparency
        if let cached, cached.size == targetSize, cached.opaque == opaque { return cached.image }
        let image = try await editor.renderOutput(size: targetSize, background: opaque ? CGColor(gray: 1, alpha: 1) : nil)
        cached = (targetSize, opaque, image)
        return image
    }

    private func scheduleEstimate() {
        estimateTask?.cancel()
        estimate = nil
        let format = format, quality = quality
        estimateTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            do {
                let image = try await image()
                let data = try await Task.detached { try PhotoComposer.encode(image, as: format, quality: quality / 100) }.value
                guard !Task.isCancelled else { return }
                estimate = "\(Int(targetSize.width)) × \(Int(targetSize.height)) · " +
                    ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func copy() {
        busy = true
        Task {
            defer { busy = false }
            do {
                try PhotoComposer.copy(try await image())
                chrome.flash("Copied")
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        busy = true
        let format = format, quality = quality
        Task {
            defer { busy = false }
            do {
                let image = try await image()
                let data = try await Task.detached { try PhotoComposer.encode(image, as: format, quality: quality / 100) }.value
                dismiss()
                actions.save(data, "\(editor.name)-edited.\(format.fileExtension)", format.type)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Shortcuts

struct PhotoShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("Tools", [("V", "Select & move"), ("C", "Crop & rotate"), ("T", "Text"), ("R", "Rectangle"), ("O", "Ellipse"),
                   ("A", "Arrow"), ("L", "Line"), ("X", "Redact"), ("P", "Pixelate"), ("H", "Highlight"),
                   ("B", "Brush"), ("E", "Eraser")]),
        ("Layers", [("⌘Z  ⇧⌘Z", "Undo, redo"), ("⌘D  ⌘J", "Duplicate"), ("⌥ drag", "Drag a copy"), ("⌫", "Delete"),
                    ("⌘G  ⇧⌘G", "Group, ungroup"), ("⌥⌘E", "Merge (or merge down)"), ("⌘]  ⌘[", "Forward, backward"),
                    ("⇧⌘]  ⇧⌘[", "To front, to back"), ("⌘A", "Select all"), ("⇧ / ⌘ click", "Add to selection, pick in a group"),
                    ("1 … 0", "Opacity 10 … 100%"), ("←↑→↓", "Nudge (⇧ for 10)"), ("⇧ drag", "Keep proportions, snap to 45°"),
                    ("⌘ drag", "Move without snapping"), ("Return", "Edit text"), ("Esc", "Deselect; cancel a crop")]),
        ("View", [("⌘0", "Fit to window"), ("⌘1", "Actual size"), ("⌘+  ⌘−", "Zoom"), ("Space drag", "Pan"),
                  ("⌘ scroll, pinch", "Zoom at the pointer"), ("\\ (hold)", "Compare with the original"), ("Tab", "Hide panels"),
                  ("[  ]", "Brush size")]),
        ("Files", [("⌘O", "Open a photo"), ("⌘C  ⌘V", "Copy, paste layers (or a picture)"), ("⇧⌘C", "Copy the finished image"),
                   ("⌘E", "Export"), ("⌘S", "Save the project")]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard Shortcuts").font(.system(size: 15, weight: .semibold))
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 16) { ForEach(groups.prefix(2), id: \.0) { group($0) } }
                VStack(alignment: .leading, spacing: 16) { ForEach(groups.suffix(2), id: \.0) { group($0) } }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
    }

    private func group(_ group: (String, [(String, String)])) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(group.0.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
            ForEach(group.1, id: \.0) { item in
                HStack {
                    Text(item.0).font(.system(size: 12, weight: .medium)).monospaced().frame(width: 104, alignment: .leading)
                    Text(item.1).font(.system(size: 12))
                }
            }
        }
    }
}

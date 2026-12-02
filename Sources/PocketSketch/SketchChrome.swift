import AppKit
import Combine
import SwiftUI

public enum SketchExportFormat: String, CaseIterable, Sendable {
    case png = "PNG", svg = "SVG", pdf = "PDF"
}

/// UI-only state shared by the toolbars.
public final class SketchChromeState: ObservableObject {
    @Published public var showingHelp = false
    @Published public var showingFind = false
    @Published public var transparentExport = false

    public init() {}
}

/// What the toolbars ask the window to do.
public struct SketchActions {
    public var export: (SketchExportFormat) -> Void
    public var insertImage: () -> Void
    public var copyPNG: () -> Void
    public var viewSize: () -> CGSize

    public init(export: @escaping (SketchExportFormat) -> Void, insertImage: @escaping () -> Void,
                copyPNG: @escaping () -> Void, viewSize: @escaping () -> CGSize) {
        self.export = export
        self.insertImage = insertImage
        self.copyPNG = copyPNG
        self.viewSize = viewSize
    }
}

/// Hosts the AppKit canvas inside SwiftUI.
struct CanvasHost: NSViewRepresentable {
    let canvas: SketchCanvasView
    func makeNSView(context: Context) -> SketchCanvasView { canvas }
    func updateNSView(_ view: SketchCanvasView, context: Context) {}
}

/// Toolbars and panels floating over the canvas.
public struct SketchChrome: View {
    @ObservedObject var editor: SketchEditor
    @ObservedObject var chrome: SketchChromeState
    let canvas: SketchCanvasView
    let actions: SketchActions

    /// Smallest window the toolbars fit in (checked by ChromeLayoutTests).
    public static let minimumSize = CGSize(width: 640, height: 420)
    /// Height of the title bar row; its centre lines up with the traffic lights.
    static let titleBarHeight: CGFloat = 32
    /// Space taken by the close, minimise and zoom buttons.
    static let trafficLightsWidth: CGFloat = 78

    public init(editor: SketchEditor, chrome: SketchChromeState, canvas: SketchCanvasView, actions: SketchActions) {
        self.editor = editor
        self.chrome = chrome
        self.canvas = canvas
        self.actions = actions
    }

    public var body: some View {
        ZStack {
            CanvasHost(canvas: canvas).ignoresSafeArea()
            VStack(spacing: 8) {
                // The top bar lives in the title bar row, centred on the traffic lights,
                // with the page menu right beside them (like a native toolbar).
                TopBar(editor: editor, chrome: chrome, actions: actions)
                    .padding(.leading, Self.trafficLightsWidth)
                    .padding(.trailing, 10)
                    .frame(height: Self.titleBarHeight)
                    .background(WindowDragArea())
                // Find sits on its own row so the top bar never runs out of room.
                if chrome.showingFind {
                    FindBar(editor: editor, chrome: chrome, actions: actions)
                        .padding(.trailing, StylePanel.width + 22)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                Spacer(minLength: 0)
                ToolBar(editor: editor, actions: actions)
                    .padding(.bottom, 12)
            }
            .ignoresSafeArea(.container, edges: .top)
            HStack {
                Spacer()
                if showsStylePanel {
                    StylePanel(editor: editor)
                        .padding(.trailing, 12)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(.top, Self.titleBarHeight + (chrome.showingFind ? 52 : 12))
            .padding(.bottom, 80)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .top)
        }
        .animation(.snappy(duration: 0.2), value: showsStylePanel)
        .sheet(isPresented: $chrome.showingHelp) { ShortcutsSheet() }
        // The window can't shrink below what the toolbars need.
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    }

    private var showsStylePanel: Bool {
        switch editor.tool {
        case .select: !editor.selection.isEmpty && editor.editingTextID == nil
        case .hand: false
        default: true
        }
    }
}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var editor: SketchEditor
    @ObservedObject var chrome: SketchChromeState
    let actions: SketchActions
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        HStack(spacing: 8) {
            pageMenu
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button { editor.undoManager.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help("Undo (⌘Z)")
                    .disabled(!editor.undoManager.canUndo)
                Button { editor.undoManager.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help("Redo (⇧⌘Z)")
                    .disabled(!editor.undoManager.canRedo)
            }
            .id(editor.revision)
            zoomMenu
            exportMenu
            Button { chrome.showingFind.toggle() } label: { Image(systemName: "magnifyingglass") }
                .help("Find (⌘F)")
            Button { chrome.showingHelp = true } label: { Image(systemName: "keyboard") }
                .help("Keyboard shortcuts (?)")
        }
        .buttonStyle(.glass)
        .controlSize(.regular)
        .alert("Rename Page", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { editor.renamePage(editor.page.id, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var pageMenu: some View {
        Menu {
            ForEach(editor.document.pages) { page in
                Button { editor.selectPage(page.id) } label: {
                    if page.id == editor.page.id { Label(page.name, systemImage: "checkmark") } else { Text(page.name) }
                }
            }
            Divider()
            Button("New Page") { editor.addPage() }
            Button("Rename Page…") { newName = editor.page.name; renaming = true }
            Button("Delete Page", role: .destructive) { editor.deletePage(editor.page.id) }
                .disabled(editor.document.pages.count < 2)
        } label: {
            Text(editor.page.name).lineLimit(1).truncationMode(.tail)
        }
        .menuStyle(.button)
        .frame(minWidth: 60, maxWidth: 180, alignment: .leading)
        .layoutPriority(-1)
        .id("\(editor.revision)-\(editor.document.currentPageID)")
    }

    private var zoomMenu: some View {
        Menu {
            Button("Zoom In") { editor.zoomIn(viewSize: actions.viewSize()) }.keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { editor.zoomOut(viewSize: actions.viewSize()) }.keyboardShortcut("-", modifiers: .command)
            Button("Zoom to 100%") { editor.resetZoom(viewSize: actions.viewSize()) }.keyboardShortcut("0", modifiers: .command)
            Button("Zoom to Fit") { editor.zoomToFit(viewSize: actions.viewSize()) }.keyboardShortcut("1", modifiers: .shift)
            Button("Zoom to Selection") { editor.zoomToSelection(viewSize: actions.viewSize()) }.keyboardShortcut("2", modifiers: .shift)
            Divider()
            BackgroundMenu(editor: editor)
            Divider()
            Toggle("Show Grid", isOn: $editor.showGrid)
            Toggle("Snap to Grid", isOn: $editor.snapToGrid)
            Toggle("Snap to Shapes", isOn: $editor.snapToShapes)
        } label: {
            ZoomLabel(editor: editor)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Zoom and grid")
    }

    private var exportMenu: some View {
        Menu {
            Section(editor.selection.isEmpty ? "Export Page" : "Export Selection") {
                Button("PNG…") { actions.export(.png) }
                Button("SVG…") { actions.export(.svg) }
                Button("PDF…") { actions.export(.pdf) }
            }
            Toggle("Transparent Background", isOn: $chrome.transparentExport)
            Divider()
            Button("Copy as PNG") { actions.copyPNG() }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Export")
    }
}

/// Find text across all pages (⌘F).
struct FindBar: View {
    @ObservedObject var editor: SketchEditor
    @ObservedObject var chrome: SketchChromeState
    let actions: SketchActions
    @State private var query = ""
    @State private var resultIndex = 0
    @FocusState private var findFocused: Bool

    var body: some View { findField }

    private var findField: some View {
        let results = editor.find(query)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find text", text: $query)
                .textFieldStyle(.plain)
                .frame(width: 150)
                .focused($findFocused)
                .onSubmit { step(results, by: 1) }
                .onChange(of: query) { resultIndex = 0; if let first = results.first { editor.reveal(first, viewSize: actions.viewSize()) } }
                .onExitCommand { chrome.showingFind = false }
            if !query.isEmpty {
                Text(results.isEmpty ? "None" : "\(min(resultIndex + 1, results.count)) of \(results.count)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Button { step(results, by: -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(results.isEmpty)
                Button { step(results, by: 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(results.isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .pocketGlass(in: Capsule())
        .onAppear { findFocused = true }
    }

    private func step(_ results: [SketchEditor.FindResult], by delta: Int) {
        guard !results.isEmpty else { return }
        resultIndex = (resultIndex + delta + results.count) % results.count
        editor.reveal(results[resultIndex], viewSize: actions.viewSize())
    }
}

/// Shows the zoom level; refreshes with the canvas (zoom isn't a published property).
struct ZoomLabel: View {
    @ObservedObject var editor: SketchEditor
    @State private var zoom: CGFloat = 1
    let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        Text("\(Int((zoom * 100).rounded()))%")
            .monospacedDigit()
            .frame(minWidth: 44)
            .onReceive(timer) { _ in if editor.camera.zoom != zoom { zoom = editor.camera.zoom } }
            .onAppear { zoom = editor.camera.zoom }
    }
}

// MARK: - Tool bar

struct ToolBar: View {
    @ObservedObject var editor: SketchEditor
    let actions: SketchActions
    @AppStorage("sketchLastGeo") private var lastGeo = SketchTool.rectangle.rawValue

    private let geoTools: [(SketchTool, String, String)] = [
        (.rectangle, "rectangle", "Rectangle (R)"),
        (.ellipse, "circle", "Ellipse (O)"),
        (.diamond, "diamond", "Diamond"),
        (.triangle, "triangle", "Triangle"),
    ]

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 4) {
                tool(.select, "cursorarrow", "Select (V)")
                tool(.hand, "hand.raised", "Hand (H, or hold Space)")
                divider
                tool(.draw, "pencil.tip", "Pen (D)")
                tool(.highlight, "highlighter", "Highlighter (M)")
                tool(.eraser, "eraser", "Eraser (E)")
                divider
                geoMenu
                tool(.arrow, "arrow.up.right", "Arrow (A)")
                tool(.line, "line.diagonal", "Line (L)")
                tool(.text, "textformat", "Text (T)")
                tool(.note, "note.text", "Sticky note (N)")
                Button(action: actions.insertImage) {
                    Image(systemName: "photo").frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .help("Insert image")
                divider
                Button { editor.toolLocked.toggle() } label: {
                    Image(systemName: editor.toolLocked ? "lock.fill" : "lock.open")
                        .frame(width: 30, height: 30)
                        .foregroundStyle(editor.toolLocked ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
                .help("Keep shape tools selected (Q)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .pocketGlass(in: Capsule())
        }
    }

    private var divider: some View {
        Divider().frame(height: 20).padding(.horizontal, 2)
    }

    private func tool(_ tool: SketchTool, _ symbol: String, _ help: String) -> some View {
        Button { editor.tool = tool } label: {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .frame(width: 30, height: 30)
                .background(editor.tool == tool ? Color.accentColor.opacity(0.22) : .clear, in: .circle)
                .foregroundStyle(editor.tool == tool ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var geoMenu: some View {
        let current = geoTools.first { $0.0.rawValue == lastGeo } ?? geoTools[0]
        let active = geoTools.contains { $0.0 == editor.tool }
        return Menu {
            ForEach(geoTools, id: \.0) { item in
                Button { lastGeo = item.0.rawValue; editor.tool = item.0 } label: { Label(item.2, systemImage: item.1) }
            }
        } label: {
            Image(systemName: current.1)
        } primaryAction: {
            editor.tool = current.0
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 30, height: 30)
        .background(active ? Color.accentColor.opacity(0.22) : .clear, in: .circle)
        .foregroundStyle(active ? Color.accentColor : .primary)
        .help("Shapes")
        .onChange(of: editor.tool) { if geoTools.contains(where: { $0.0 == editor.tool }) { lastGeo = editor.tool.rawValue } }
    }
}

// MARK: - Style panel

struct StylePanel: View {
    @ObservedObject var editor: SketchEditor

    /// Outer width of the panel; every section must fit inside it (see ChromeLayoutTests).
    static let width: CGFloat = 216

    var body: some View {
        let sections = StylePanelSections(editor: editor)
            .frame(width: Self.width, alignment: .leading)
        // Scroll only when the panel is taller than the space the window gives it.
        ViewThatFits(in: .vertical) {
            sections
            ScrollView { sections }.scrollIndicators(.automatic)
        }
        .frame(width: Self.width)
        .pocketGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(.rect(cornerRadius: 16))
    }
}

/// The panel's contents at their natural size, so tests can check they fit.
struct StylePanelSections: View {
    @ObservedObject var editor: SketchEditor
    @Environment(\.colorScheme) private var scheme

    /// Swatches show the colours as they'll appear on this page's background.
    private var pageTheme: SketchTheme {
        SketchTheme.forPage(editor.page, systemDark: NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    private var kinds: Set<ShapeKind> {
        if editor.tool == .select { return Set(editor.selectedShapes.map(\.kind)) }
        return editor.tool.shapeKind.map { [$0] } ?? (editor.tool == .draw ? [.draw] : editor.tool == .highlight ? [.highlight] : [])
    }

    private let colors: [SketchColor] = [.black, .grey, .lightViolet, .violet, .blue, .lightBlue, .yellow, .orange, .green, .lightGreen, .lightRed, .red, .white]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if editor.tool == .eraser {
                section("Eraser") {
                    Picker("", selection: $editor.eraserMode) {
                        Text("Whole").tag(EraserMode.whole)
                        Text("Partial").tag(EraserMode.partial)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(editor.eraserMode == .whole ? "Removes whatever you touch." : "Cuts pen strokes where you erase.")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                colorGrid
                opacity
                if !kinds.subtracting([.image]).isEmpty { sizes }
                if !kinds.intersection([.draw, .rectangle, .ellipse, .diamond, .triangle, .arrow]).isEmpty { dashes }
                if !kinds.intersection([.draw, .rectangle, .ellipse, .diamond, .triangle]).isEmpty { fills }
                if !kinds.intersection([.text, .note, .rectangle, .ellipse, .diamond, .triangle, .arrow]).isEmpty { fonts }
                if !kinds.intersection([.text, .note, .rectangle, .ellipse, .diamond, .triangle]).isEmpty { alignment }
                if kinds.contains(.arrow) { arrows }
            }
        }
        .padding(12)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private var colorGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 28), spacing: 4), count: 5), spacing: 6) {
            ForEach(colors, id: \.self) { color in
                Button { editor.setStyle { $0.color = color } } label: {
                    Circle()
                        .fill(Color(cgColor: pageTheme.solid(color)))
                        .overlay(Circle().strokeBorder(.primary.opacity(color == .white ? 0.25 : 0), lineWidth: 1))
                        .frame(width: 22, height: 22)
                        .padding(3)
                        .overlay(Circle().strokeBorder(editor.style.color == color ? Color.accentColor : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .help(color.rawValue)
            }
        }
    }

    private var opacity: some View {
        section("Opacity") {
            Slider(value: Binding(get: { editor.style.opacity }, set: { value in editor.setStyle { $0.opacity = value } }), in: 0.1...1)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sizes: some View {
        section("Size") {
            Picker("", selection: Binding(get: { editor.style.size }, set: { value in editor.setStyle { $0.size = value } })) {
                ForEach(SketchSize.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var dashes: some View {
        section("Line") {
            HStack(spacing: 6) {
                ForEach(SketchDash.allCases, id: \.self) { dash in
                    choice(editor.style.dash == dash, help: dash.rawValue.capitalized) { editor.setStyle { $0.dash = dash } } label: {
                        DashPreview(dash: dash)
                    }
                }
            }
        }
    }

    private var fills: some View {
        section("Fill") {
            HStack(spacing: 6) {
                ForEach(SketchFill.allCases, id: \.self) { fill in
                    choice(editor.style.fill == fill, help: fill.rawValue.capitalized) { editor.setStyle { $0.fill = fill } } label: {
                        FillPreview(fill: fill, color: editor.style.color)
                    }
                }
            }
        }
    }

    private var fonts: some View {
        section("Font") {
            HStack(spacing: 6) {
                ForEach(SketchFont.allCases, id: \.self) { font in
                    choice(editor.style.font == font, help: font.rawValue.capitalized) { editor.setStyle { $0.font = font } } label: {
                        Text("Aa").font(Font(SketchFonts.font(font, size: 15)))
                    }
                }
            }
        }
    }

    private var alignment: some View {
        section("Align") {
            Picker("", selection: Binding(get: { editor.style.align }, set: { value in editor.setStyle { $0.align = value } })) {
                Image(systemName: "text.alignleft").tag(SketchAlign.start)
                Image(systemName: "text.aligncenter").tag(SketchAlign.middle)
                Image(systemName: "text.alignright").tag(SketchAlign.end)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var arrows: some View {
        section("Arrowheads") {
            HStack(spacing: 6) {
                headMenu(editor.style.startArrowhead, help: "Start", flipped: true) { head in editor.setStyle { $0.startArrowhead = head } }
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                headMenu(editor.style.endArrowhead, help: "End", flipped: false) { head in editor.setStyle { $0.endArrowhead = head } }
            }
            if editor.tool == .select {
                let elbow = editor.selectedShapes.contains { $0.elbow == true }
                Picker("", selection: Binding(get: { elbow }, set: { editor.setArrowRouting(elbow: $0) })) {
                    Text("Straight").tag(false)
                    Text("Elbow").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Drag the middle handle to curve. Hold ⌘ while drawing to not attach, ⌥ to attach exactly.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func headMenu(_ current: Arrowhead, help: String, flipped: Bool, set: @escaping (Arrowhead) -> Void) -> some View {
        Menu {
            ForEach(Arrowhead.allCases, id: \.self) { head in
                Button { set(head) } label: {
                    if head == current { Label(head.rawValue.capitalized, systemImage: "checkmark") } else { Text(head.rawValue.capitalized) }
                }
            }
        } label: {
            Text(current.rawValue.capitalized).lineLimit(1)
        }
        .menuStyle(.button)
        .controlSize(.small)
        .frame(maxWidth: .infinity)
        .help("\(help) arrowhead")
    }

    private func choice<Label: View>(_ selected: Bool, help: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct DashPreview: View {
    let dash: SketchDash
    var body: some View {
        Canvas { context, size in
            var path = Path()
            if dash == .draw {
                path.move(to: CGPoint(x: 4, y: size.height / 2 + 2))
                path.addCurve(to: CGPoint(x: size.width - 4, y: size.height / 2 - 2),
                              control1: CGPoint(x: size.width * 0.35, y: size.height / 2 - 6),
                              control2: CGPoint(x: size.width * 0.6, y: size.height / 2 + 6))
            } else {
                path.move(to: CGPoint(x: 4, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width - 4, y: size.height / 2))
            }
            let style: StrokeStyle = switch dash {
            case .dashed: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4])
            case .dotted: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [0.1, 4.5])
            default: StrokeStyle(lineWidth: 2, lineCap: .round)
            }
            context.stroke(path, with: .foreground, style: style)
        }
        .frame(width: 30, height: 18)
    }
}

private struct FillPreview: View {
    let fill: SketchFill
    let color: SketchColor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = scheme == .dark ? SketchTheme.dark : SketchTheme.light
        ZStack {
            switch fill {
            case .none: Color.clear
            case .semi: Color(cgColor: theme.paper)
            case .solid: Color(cgColor: theme.tint(color))
            case .pattern:
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: theme.paper)))
                    var lines = Path()
                    var x: CGFloat = -size.height
                    while x < size.width { lines.move(to: CGPoint(x: x, y: size.height)); lines.addLine(to: CGPoint(x: x + size.height, y: 0)); x += 4 }
                    context.stroke(lines, with: .color(Color(cgColor: theme.pattern(color))), lineWidth: 1)
                }
            }
        }
        .frame(width: 18, height: 14)
        .clipShape(.rect(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(cgColor: theme.solid(color)), lineWidth: 1.5))
    }
}

// MARK: - Shortcuts

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("Tools", [("V", "Select"), ("H / Space", "Hand"), ("D", "Pen"), ("M", "Highlighter"), ("E", "Eraser"), ("R", "Rectangle"),
                   ("O", "Ellipse"), ("A", "Arrow"), ("L", "Line"), ("T", "Text"), ("N", "Sticky note"), ("Q", "Keep tool selected")]),
        ("Edit", [("⌘Z / ⇧⌘Z", "Undo / Redo"), ("⌘C ⌘X ⌘V", "Copy, cut, paste"), ("⌘D", "Duplicate"), ("⌥-drag", "Duplicate while moving"),
                  ("⌘G / ⇧⌘G", "Group / Ungroup"), ("⇧⌘L", "Lock"), ("] [", "Forward / Backward"), ("⌘] ⌘[", "Front / Back"),
                  ("Arrows / ⇧", "Nudge 1 / 10"), ("Return", "Edit text"), ("⌘B ⌘I ⌘U", "Bold, italic, underline (while typing)"),
                  ("⌘Return", "Finish text; next sticky note")]),
        ("Drawing", [("⇧", "Keep proportions / snap angles / lock axis"), ("⌥", "Resize from centre; attach arrow exactly"),
                     ("⌘", "Pause snapping; don't attach arrow; marquee must contain")]),
        ("View", [("Pinch / ⌘-scroll / wheel", "Zoom"), ("Two-finger scroll", "Pan"), ("⌘= ⌘- ⌘0", "Zoom in, out, 100%"),
                  ("⇧1 / ⇧2", "Zoom to fit / selection"), ("⌘F", "Find text"), ("⇧⌘C", "Copy as PNG")]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sketch Shortcuts").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.0).font(.headline)
                            ForEach(group.1, id: \.0) { item in
                                HStack(alignment: .top) {
                                    Text(item.0).font(.system(.body, design: .monospaced)).frame(width: 190, alignment: .leading)
                                    Text(item.1).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
    }
}

/// Empty parts of the title bar row move the window (and double-click zooms it),
/// since the canvas fills the whole window including the title bar.
struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .onTapGesture(count: 2) { NSApp.keyWindow?.performZoom(nil) }
            .allowsWindowActivationEvents(true)
    }
}

/// Background choices for the current page: automatic, presets, or any colour.
struct BackgroundMenu: View {
    @ObservedObject var editor: SketchEditor

    var body: some View {
        Menu("Background") {
            Button { editor.setBackground(nil) } label: {
                Label { Text("Automatic (Light/Dark)") } icon: { Image(nsImage: Self.swatch(nil, selected: editor.page.background == nil)) }
            }
            Divider()
            ForEach(SketchTheme.backgroundPresets, id: \.hex) { preset in
                Button { editor.setBackground(preset.hex) } label: {
                    Label { Text(preset.name) } icon: { Image(nsImage: Self.swatch(SketchTheme.parseHex(preset.hex), selected: editor.page.background == preset.hex)) }
                }
            }
            Divider()
            Button("Custom…") { BackgroundColorPicker.shared.show(for: editor) }
        }
    }

    /// A small round colour swatch; "automatic" is split light and dark. Checked when selected.
    static func swatch(_ value: UInt32?, selected: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            if let value {
                NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1).setFill()
                circle.fill()
            } else {
                NSColor(white: 0.97, alpha: 1).setFill()
                circle.fill()
                NSGraphicsContext.saveGraphicsState()
                circle.addClip()
                NSColor(white: 0.08, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            (selected ? NSColor.controlAccentColor : NSColor(white: 0.5, alpha: 0.6)).setStroke()
            circle.lineWidth = selected ? 2 : 1
            circle.stroke()
            return true
        }
        return image
    }
}

/// The system colour panel, applying the chosen colour as the page background.
/// It only sends the colour when the mouse is released, so each pick is one undo step.
@MainActor
final class BackgroundColorPicker: NSObject {
    static let shared = BackgroundColorPicker()
    private weak var editor: SketchEditor?

    func show(for editor: SketchEditor) {
        self.editor = editor
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = false
        if let current = editor.page.background.flatMap(SketchTheme.parseHex) {
            panel.color = NSColor(srgbRed: CGFloat((current >> 16) & 0xFF) / 255, green: CGFloat((current >> 8) & 0xFF) / 255, blue: CGFloat(current & 0xFF) / 255, alpha: 1)
        }
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ panel: NSColorPanel) {
        editor?.setBackground(SketchTheme.hexString(panel.color))
    }
}

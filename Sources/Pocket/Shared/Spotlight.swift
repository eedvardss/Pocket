import Cocoa
import PocketSketch
import SwiftUI

// Pocket's window language, taken from macOS 27 Spotlight: a tall floating capsule and rounded panels of
// rows, both heavy glass (a behind-window blur under a near-opaque tint), a bright hairline rim and a deep
// soft shadow. No title bars; Esc closes. Proportions are measured from Spotlight itself.

/// Spotlight's measurements, in points.
enum Spot {
    static let width: CGFloat = 640
    static let barHeight: CGFloat = 86
    static let gap: CGFloat = 11
    static let panelRadius: CGFloat = 30
    static let rowHeight: CGFloat = 48
    static let sidePadding: CGFloat = 38
    static let iconColumn: CGFloat = 40
    static let labelColumn: CGFloat = 82
    static let panelPadding: CGFloat = 12
    static let barFont: CGFloat = 23
    static let rowFont: CGFloat = 17
    static let detailFont: CGFloat = 14
    static let hintFont: CGFloat = 16
    static let iconSize: CGFloat = 21
    /// Room around the glass inside its window for the shadow to fade out.
    static let shadowInsets = EdgeInsets(top: 30, leading: 70, bottom: 90, trailing: 70)
}

// MARK: - Glass

/// The system's behind-window blur, shaped by a stretchable mask so the window server clips it exactly to
/// the rounded shape (a SwiftUI clip shape doesn't reach into an AppKit view).
struct BehindWindowBlur: NSViewRepresentable {
    var cornerRadius: CGFloat
    var dark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = dark ? .hudWindow : .popover
        view.appearance = NSAppearance(named: dark ? .vibrantDark : .vibrantLight)
        view.maskImage = Self.mask(cornerRadius)
    }

    static func mask(_ radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// For rendering offscreen (tests and design images): an already-blurred copy of what's behind, in the
/// coordinates of the `spotlightCanvas` space. Surfaces show their part of it in place of the system's
/// behind-window blur, which only exists for windows on screen.
struct SpotlightMockBackdrop {
    var blurred: Image
    var size: CGSize
}

private struct SpotlightMockBackdropKey: EnvironmentKey {
    static let defaultValue: SpotlightMockBackdrop? = nil
}

extension EnvironmentValues {
    var spotlightMockBackdrop: SpotlightMockBackdrop? {
        get { self[SpotlightMockBackdropKey.self] }
        set { self[SpotlightMockBackdropKey.self] = newValue }
    }
}

/// Spotlight's surface: heavy blur under a near-opaque tint, a hairline rim that catches light along the
/// top edge, and a soft shadow that is drawn only outside the shape, so nothing shows through the glass.
struct SpotlightSurface: ViewModifier {
    enum Depth { case deep, tight }

    var cornerRadius: CGFloat
    /// Dark-mode tint opacity at the top and bottom. Measured on Spotlight: the bar runs from about #03 at
    /// the top to #19 at the bottom, the panel sits around #12–#25.
    var darkTint: (top: Double, bottom: Double)
    var depth: Depth
    @Environment(\.colorScheme) private var scheme
    @Environment(\.spotlightMockBackdrop) private var mock

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = scheme == .dark
        let tint = dark ? [Color.black.opacity(darkTint.top), Color.black.opacity(darkTint.bottom)]
                        : [Color.white.opacity(0.78), Color.white.opacity(0.64)]
        return content
            .background {
                ZStack {
                    if let mock {
                        GeometryReader { geometry in
                            let frame = geometry.frame(in: .named("spotlightCanvas"))
                            mock.blurred
                                .resizable()
                                .frame(width: mock.size.width, height: mock.size.height)
                                .position(x: mock.size.width / 2 - frame.minX, y: mock.size.height / 2 - frame.minY)
                        }
                    } else {
                        BehindWindowBlur(cornerRadius: cornerRadius, dark: dark)
                    }
                    shape.fill(LinearGradient(colors: tint, startPoint: .top, endPoint: .bottom))
                }
                .clipShape(shape)
            }
            .background { SpotlightShadow(shape: shape, depth: depth, dark: dark) }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: SpotlightGlassFramesKey.self,
                                           value: [geometry.frame(in: .named(SpotlightRoot<EmptyView>.space))])
                }
            }
            .overlay {
                shape.strokeBorder(LinearGradient(
                    colors: dark ? [.white.opacity(0.32), .white.opacity(0.09), .white.opacity(0.18)]
                                 : [.white.opacity(0.95), .black.opacity(0.07), .black.opacity(0.12)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// A shadow around a shape and never under it.
private struct SpotlightShadow<S: SwiftUI.Shape>: View {
    var shape: S
    var depth: SpotlightSurface.Depth
    var dark: Bool

    var body: some View {
        ZStack {
            if depth == .deep {
                shape.fill(.black).shadow(color: .black.opacity(dark ? 0.55 : 0.20), radius: 34, y: 18)
            } else {
                shape.fill(.black).shadow(color: .black.opacity(dark ? 0.40 : 0.14), radius: 10, y: 4)
            }
            shape.fill(.black).shadow(color: .black.opacity(dark ? 0.35 : 0.10), radius: 3, y: 1)
        }
        .mask {
            Rectangle()
                .padding(-140)
                .overlay(shape.fill(.black).blendMode(.destinationOut))
                .compositingGroup()
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Spotlight glass. Bars are darker than panels and lighten toward the bottom edge, as in Spotlight.
    func spotlightSurface(cornerRadius: CGFloat, darkTint: (top: Double, bottom: Double) = (0.48, 0.36),
                          depth: SpotlightSurface.Depth = .deep) -> some View {
        modifier(SpotlightSurface(cornerRadius: cornerRadius, darkTint: darkTint, depth: depth))
    }
}

// MARK: - Bar

/// Spotlight's caret: a thin bright bar with a warm and cool glow. Only drawn in offscreen renders, where
/// a real text field can't be drawn; on screen the text field draws the system's own.
struct SpotlightCaret: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Capsule()
            .fill(scheme == .dark ? Color.white : Color.black.opacity(0.85))
            .frame(width: 2.5, height: 26)
            .shadow(color: Color(red: 1, green: 0.76, blue: 0.42).opacity(scheme == .dark ? 0.9 : 0.5), radius: 5, x: -1)
            .shadow(color: Color(red: 0.5, green: 0.72, blue: 1).opacity(scheme == .dark ? 0.6 : 0.35), radius: 10, x: 1)
    }
}

/// The floating capsule: an optional monochrome symbol, the main content, an optional trailing control.
struct SpotlightBar<Center: View, Trailing: View>: View {
    var symbol: String?
    var symbolTint: Color? = nil
    var width: CGFloat = Spot.width
    /// A panel sits right below: keep the shadow tight so the gap between them stays clean.
    var panelBelow = true
    @ViewBuilder var center: Center
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(symbolTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                    .frame(width: 28)
                    .contentTransition(.symbolEffect(.replace))
            }
            center.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, Spot.sidePadding)
        .frame(width: width, height: Spot.barHeight)
        .contentShape(Capsule())
        .spotlightSurface(cornerRadius: Spot.barHeight / 2, darkTint: (0.95, 0.45), depth: panelBelow ? .tight : .deep)
    }
}

extension SpotlightBar where Trailing == EmptyView {
    init(symbol: String? = nil, symbolTint: Color? = nil, width: CGFloat = Spot.width, panelBelow: Bool = true,
         @ViewBuilder center: () -> Center) {
        self.init(symbol: symbol, symbolTint: symbolTint, width: width, panelBelow: panelBelow, center: center, trailing: { EmptyView() })
    }
}

/// Large text in the bar.
struct SpotlightBarText: View {
    var text: String
    var size: CGFloat = Spot.barFont

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// The bar's text field. Offscreen it is drawn as text with Spotlight's caret, since AppKit text fields
/// can't be rendered there.
struct SpotlightField: View {
    var placeholder: String
    @Binding var text: String
    var size: CGFloat = Spot.barFont
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}
    @Environment(\.spotlightMockBackdrop) private var mock

    var body: some View {
        if mock != nil {
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: size))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    SpotlightCaret().offset(x: -1)
                } else {
                    SpotlightBarText(text: text, size: size)
                }
            }
        } else {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: size))
                .focused(focused)
                .onSubmit(onSubmit)
        }
    }
}

/// A progress ring for the bar: a true fraction when known, otherwise spinning. With `cancel`, hovering
/// turns it into a cancel button.
struct SpotlightRing: View {
    var fraction: Double?
    var cancel: (() -> Void)?
    @State private var hovering = false
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.16), lineWidth: 3)
            Circle()
                .trim(from: 0, to: fraction ?? 0.28)
                .stroke(.primary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90 + (fraction == nil && spin ? 360 : 0)))
                .animation(fraction == nil ? .linear(duration: 1).repeatForever(autoreverses: false) : .smooth, value: spin)
                .animation(.smooth(duration: 0.3), value: fraction)
            if hovering, cancel != nil {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .onTapGesture { cancel?() }
        .onAppear { spin = true }
        .help(cancel == nil ? "" : "Cancel")
        .accessibilityElement()
        .accessibilityLabel(fraction.map { "\(Int($0 * 100)) percent" } ?? "In progress")
        .accessibilityAddTraits(cancel == nil ? [] : .isButton)
        .accessibilityAction { cancel?() }
    }
}

/// The bar's round action button (white disc with a dark glyph in dark mode).
struct SpotlightBarButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(scheme == .dark ? Color.black.opacity(0.85) : Color.white,
                                 scheme == .dark ? Color.white : Color.black.opacity(0.85))
                .shadow(color: scheme == .dark ? .white.opacity(0.18) : .black.opacity(0.15), radius: 8)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// A finished mark for the bar.
struct SpotlightDoneMark: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Monochrome, like the bar's other round controls.
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 30, weight: .regular))
            .symbolRenderingMode(.palette)
            .foregroundStyle(scheme == .dark ? Color.black.opacity(0.85) : Color.white,
                             scheme == .dark ? Color.white : Color.black.opacity(0.85))
    }
}

// MARK: - Panel and rows

/// The rounded panel below the bar (or on its own).
struct SpotlightList<Content: View>: View {
    var width: CGFloat = Spot.width
    @ViewBuilder var content: Content
    @Namespace private var selection

    var body: some View {
        VStack(spacing: 0) { content }
            .environment(\.spotlightSelection, selection)
            .padding(.vertical, Spot.panelPadding)
            .frame(width: width)
            .spotlightSurface(cornerRadius: Spot.panelRadius)
    }
}

/// One Spotlight row: symbol (or any icon), title, optional detail, a key hint at the right. Clicking runs
/// `action`; hovering selects it.
struct SpotlightRow<Icon: View, Accessory: View>: View {
    var title: String
    var detail: String?
    var hint: String?
    var selected = false
    var action: (() -> Void)?
    var hover: (() -> Void)?
    /// Drawn in place of the title and detail (a rename: old name → new name).
    var label: AnyView? = nil
    @ViewBuilder var icon: Icon
    @ViewBuilder var accessory: Accessory
    @Environment(\.spotlightSelection) private var selectionSpace

    var body: some View {
        HStack(spacing: 0) {
            icon
                .frame(width: Spot.labelColumn - Spot.iconColumn + 4, alignment: .leading)
                .padding(.leading, Spot.iconColumn - 4)
            VStack(alignment: .leading, spacing: 2) {
                if let label {
                    label
                } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: Spot.rowFont))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let detail {
                        Text(detail)
                            .font(.system(size: Spot.detailFont))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                }
                accessory
            }
            Spacer(minLength: 12)
            if let hint {
                SpotlightHint(text: hint).padding(.trailing, Spot.sidePadding)
            }
        }
        .frame(height: Spot.rowHeight)
        .background {
            if selected {
                let highlight = RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.primary.opacity(0.13))
                    .padding(.horizontal, Spot.panelPadding)
                    .padding(.vertical, 1)
                if let selectionSpace {
                    highlight.matchedGeometryEffect(id: "selection", in: selectionSpace)
                } else {
                    highlight
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { action?() }
        .onHover { if $0 { hover?() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(action == nil ? [] : .isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { action?() }
    }
}

extension SpotlightRow where Icon == SpotlightSymbol, Accessory == EmptyView {
    init(symbol: String, title: String, detail: String? = nil, hint: String? = nil, selected: Bool = false, tint: Color? = nil,
         action: (() -> Void)? = nil, hover: (() -> Void)? = nil) {
        self.init(title: title, detail: detail, hint: hint, selected: selected, action: action, hover: hover,
                  icon: { SpotlightSymbol(name: symbol, tint: tint) }, accessory: { EmptyView() })
    }
}

extension SpotlightRow where Icon == SpotlightSymbol {
    init(symbol: String, title: String, detail: String? = nil, hint: String? = nil, selected: Bool = false, tint: Color? = nil,
         action: (() -> Void)? = nil, hover: (() -> Void)? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.init(title: title, detail: detail, hint: hint, selected: selected, action: action, hover: hover,
                  icon: { SpotlightSymbol(name: symbol, tint: tint) }, accessory: accessory)
    }
}

/// A row's monochrome symbol.
struct SpotlightSymbol: View {
    var name: String
    var tint: Color?

    var body: some View {
        Image(systemName: name)
            .font(.system(size: Spot.iconSize, weight: .regular))
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
            .frame(width: 28, alignment: .center)
    }
}

/// A key hint such as ⌘2 or ↩.
struct SpotlightHint: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: Spot.hintFont, weight: .medium))
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }
}

struct SpotlightSectionTitle: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Spot.iconColumn - 4)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

/// A thin full-width line inside the panel, between groups of rows.
struct SpotlightSeparator: View {
    var body: some View {
        Rectangle()
            .fill(.primary.opacity(0.1))
            .frame(height: 1)
            .padding(.horizontal, Spot.sidePadding - 6)
            .padding(.vertical, 6)
    }
}

/// The hint for the row at `index` (0-based) when `selected` is selected: ↩ on the selected row, ⌘n on the
/// others.
func spotlightHint(_ index: Int, selected: Int?) -> String {
    index == selected ? "↩" : "⌘\(index + 1)"
}

// MARK: - The window

/// A key press a Spotlight window offers its content before anything else sees it.
enum SpotlightKey: Equatable {
    case up, down, enter, escape
    /// ⌘ and a character, lowercased (⌘1, ⌘O, ⌘.).
    case command(String)
    /// Plain typing (letters, digits, space), for windows without a text field (the menu searches with it).
    case typed(String)
    case backspace
}

/// A borderless, transparent floating window like Spotlight's. Takes key focus so you can type into it.
final class SpotlightWindow: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own shadow, shaped to it.
        hasShadow = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        isFloatingPanel = false
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// The window is mostly transparent room for the shadow and for the panel to grow into, so it may
    /// reach under the menu bar: AppKit would otherwise push it (and the glass) down below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Where the glass shapes are, in the window's content (top-left origin), so clicks anywhere else go
/// through to whatever is behind the window.
struct SpotlightGlassFramesKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
}

/// The shapes' frames, reported by the content.
@MainActor
final class SpotlightGlassFrames {
    var frames: [CGRect] = [] { didSet { changed() } }
    var changed: () -> Void = {}
}

/// The root of a Spotlight window: the content pinned to the top of a window that never changes size,
/// with room around it for the shadow, reporting where its glass is.
struct SpotlightRoot<Content: View>: View {
    static var space: String { "spotlightWindow" }
    let content: Content
    let glass: SpotlightGlassFrames

    var body: some View {
        content
            .padding(Spot.shadowInsets)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(SpotlightGlassFramesKey.self) { frames in
                MainActor.assumeIsolated { glass.frames = frames }
            }
    }
}

/// The controller of every Spotlight-style Pocket window: hosts the content with room for its shadow,
/// places it where Spotlight sits, routes keys, closes on Esc and (optionally) when you click elsewhere.
///
/// The window keeps one size from the moment it opens, reaching down to the bottom of the screen: the
/// panel grows and shrinks inside it with SwiftUI's own animation, never by resizing the window (a resize
/// lands a frame after the content changes, which flickered). Only the glass takes clicks.
@MainActor
private final class WeakPanel {
    weak var panel: SpotlightPanel?
    init(_ panel: SpotlightPanel) { self.panel = panel }
}

@MainActor
class SpotlightPanel: NSWindowController, NSWindowDelegate {
    /// Closes when Pocket stops being the active app, as Spotlight does. Off for tools whose results you
    /// keep looking at while working elsewhere.
    let closesWhenInactive: Bool
    /// Offered every key press first; return true when handled.
    var onKey: (SpotlightKey) -> Bool = { _ in false }
    /// Called whenever the window closes (Esc, clicking elsewhere, or `close()`).
    var onClose: () -> Void = {}
    /// Where the glass is, for letting clicks elsewhere through.
    let glass = SpotlightGlassFrames()
    /// Opening it closes every other exclusive Spotlight window, as Spotlight shows one thing at a time.
    /// Off for the keyboard lock's bar, which stays up whatever else opens.
    var isExclusive = true
    /// Shown and not closed since (kept here rather than read from the window, so tests needn't show one).
    private(set) var isOpen = false
    private static var open: [WeakPanel] = []
    private var monitor: Any?
    private var mouseMonitors: [Any] = []
    private var placed = false
    /// The content's natural size, measured once: the window is this wide, and at least this tall.
    let naturalSize: NSSize

    init<Content: View>(_ content: Content, closesWhenInactive: Bool = true) {
        self.closesWhenInactive = closesWhenInactive
        naturalSize = NSHostingView(rootView: content.padding(Spot.shadowInsets)).fittingSize
        let hosting = NSHostingView(rootView: SpotlightRoot(content: content, glass: glass))
        // The window's size is set by the panel, never by the content.
        hosting.sizingOptions = []
        let window = SpotlightWindow(size: naturalSize)
        window.contentView = hosting
        window.level = closesWhenInactive ? .floating : .normal
        super.init(window: window)
        window.delegate = self
        glass.changed = { [weak self] in self?.updateMouseThrough() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Panels are created in code") }

    var isVisible: Bool { window?.isVisible ?? false }

    func present() {
        guard let window else { return }
        Self.opening(self)
        if !placed {
            place(window)
            placed = !placesEachTime
        }
        // A menu bar app isn't frontmost when its menu is used, so it must take focus explicitly.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        startKeys()
        startMouse()
    }

    /// Closes the other open exclusive windows and records this one as open. Any job running in a closed
    /// window (a download, a speed test, naming) carries on; reopening the tool shows it.
    static func opening(_ panel: SpotlightPanel) {
        open.removeAll { $0.panel == nil || $0.panel?.isOpen == false }
        if panel.isExclusive {
            for other in open.compactMap(\.panel) where other !== panel && other.isExclusive {
                other.close()
            }
        }
        panel.isOpen = true
        if !open.contains(where: { $0.panel === panel }) { open.append(WeakPanel(panel)) }
    }

    /// The Spotlight windows open now.
    static var openPanels: [SpotlightPanel] { open.compactMap(\.panel).filter(\.isOpen) }

    override func close() {
        isOpen = false
        super.close()
    }

    /// Whether losing key focus should close a window that closes when inactive: yes when Pocket is no longer
    /// the active app or nothing of Pocket's took focus; no for Pocket's own dialogs and Quick Look.
    static func closesOnResign(appActive: Bool, newKey: NSWindow?, own: NSWindow?) -> Bool {
        guard appActive, let newKey else { return true }
        if newKey === own { return false }
        // Another Spotlight window opened: the one-window rule has already closed this one.
        if newKey is SpotlightWindow { return true }
        // Dialogs (open and save panels, alerts, the colour panel, Quick Look) are panels and keep this
        // open; one of Pocket's own windows (Photo Editor, PDF, Sketch) coming forward closes it, or it
        // would float over that window with no way to dismiss it.
        return !(newKey is NSPanel)
    }

    /// Placed again every time it opens, rather than staying where it was moved to.
    var placesEachTime = false

    /// Centred, a fifth of the way down the screen, where Spotlight appears.
    func place(_ window: NSWindow) {
        guard let screen = NSScreen.main ?? window.screen else { return }
        let glassTop = screen.frame.maxY - screen.frame.height * 0.2
        window.setFrame(Self.frame(glassTop: glassTop, centerX: screen.frame.midX, natural: naturalSize, screen: screen.visibleFrame),
                        display: false)
    }

    /// The window's one frame: as wide as the content, from just above the glass down to the bottom of
    /// the screen, so the panel can grow to its largest without the window changing.
    static func frame(glassTop: CGFloat, centerX: CGFloat, natural: NSSize, screen visible: NSRect) -> NSRect {
        let top = glassTop + Spot.shadowInsets.top
        let height = max(natural.height, top - visible.minY)
        return NSRect(x: (centerX - natural.width / 2).rounded(), y: top - height, width: natural.width, height: height)
    }

    // MARK: Keys

    private func startKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window, event.window === window else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func stopKeys() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key: SpotlightKey?
        switch (event.keyCode, modifiers) {
        case (126, []): key = .up
        case (125, []): key = .down
        case (36, []), (76, []): key = .enter
        case (53, []): key = .escape
        case (51, []): key = .backspace
        case (_, .command): key = event.charactersIgnoringModifiers.map { .command($0.lowercased()) }
        case (_, []), (_, .shift):
            // Printable characters only; arrows, function keys and the like have none worth typing.
            let typed = event.characters ?? ""
            key = !typed.isEmpty && typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
                ? .typed(typed) : nil
        default: key = nil
        }
        guard let key else { return false }
        if onKey(key) { return true }
        if key == .escape {
            close()
            return true
        }
        return false
    }

    // MARK: Clicks through the clear part

    private func startMouse() {
        guard mouseMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMouseThrough() }
        }) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.updateMouseThrough()
            return event
        }) { mouseMonitors.append(local) }
        updateMouseThrough()
    }

    private func stopMouse() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
    }

    /// Whether a point on screen is on the glass (anything else lets clicks through).
    func isOnGlass(_ screenPoint: NSPoint) -> Bool {
        guard let window, let content = window.contentView else { return false }
        let point = window.convertPoint(fromScreen: screenPoint)
        let flipped = CGPoint(x: point.x, y: content.bounds.height - point.y)
        return glass.frames.contains { $0.insetBy(dx: -2, dy: -2).contains(flipped) }
    }

    private func updateMouseThrough() {
        guard let window, window.isVisible else { return }
        let through = !isOnGlass(NSEvent.mouseLocation)
        if window.ignoresMouseEvents != through { window.ignoresMouseEvents = through }
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        stopKeys()
        stopMouse()
        onClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        // A sheet or dialog of our own (choosing a folder) doesn't count as clicking elsewhere.
        guard closesWhenInactive, window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        // Decided a moment later, once the new key window (if any) is known.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isVisible, !window.isKeyWindow, NSApp.modalWindow == nil,
                  Self.closesOnResign(appActive: NSApp.isActive, newKey: NSApp.keyWindow, own: window) else { return }
            self.close()
        }
    }
}

// MARK: - Motion

extension Spot {
    /// One spring for everything that moves; a short cross-fade with Reduce Motion.
    static func motion(reduce: Bool) -> Animation {
        reduce ? .easeInOut(duration: 0.18) : .spring(response: 0.32, dampingFraction: 0.86)
    }
}

private struct SpotlightMotion<Value: Equatable>: ViewModifier {
    var value: Value
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        content.animation(Spot.motion(reduce: reduce), value: value)
    }
}

struct SpotlightTransition: ViewModifier {
    enum Kind { case row, panel, swap }
    var kind: Kind
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        content.transition(transition)
    }

    private var transition: AnyTransition {
        if reduce { return .opacity }
        switch kind {
        case .row: return .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity)
        // Out of the bar and back into it.
        case .panel: return .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
        case .swap: return .opacity
        }
    }
}

extension View {
    /// Animates whatever changes with `value` with Pocket's spring (a cross-fade with Reduce Motion).
    func spotlightMotion<Value: Equatable>(_ value: Value) -> some View {
        modifier(SpotlightMotion(value: value))
    }

    /// How rows, panels and swapped bar content come and go.
    func spotlightTransition(_ kind: SpotlightTransitionKind) -> some View {
        modifier(SpotlightTransition(kind: kind))
    }
}

typealias SpotlightTransitionKind = SpotlightTransition.Kind

/// The list's selection highlight glides from row to row.
private struct SpotlightSelectionKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var spotlightSelection: Namespace.ID? {
        get { self[SpotlightSelectionKey.self] }
        set { self[SpotlightSelectionKey.self] = newValue }
    }
}

// MARK: - Action lists

/// A row of a Spotlight panel and what choosing it does. Rows without an action are information only and
/// are skipped by the keyboard.
struct SpotlightItem: Identifiable {
    var id: String
    var symbol: String
    /// An app's own icon in place of the symbol.
    var image: NSImage? = nil
    /// Any view in place of the symbol (a thumbnail).
    var icon: AnyView? = nil
    /// Any view in place of the title and detail.
    var label: AnyView? = nil
    var title: String
    var detail: String? = nil
    var tint: Color? = nil
    /// A section title shown above this row.
    var section: String? = nil
    /// A word before the key hint, saying what choosing the row does when that isn't obvious ("Quit").
    var verb: String? = nil
    /// A thin line above the row, starting a new group.
    var separatorAbove = false
    /// A file the row can be dragged out as.
    var file: URL? = nil
    /// The row's context menu.
    var menu: (() -> AnyView)? = nil
    var action: (() -> Void)? = nil
}

/// Lets a view that owns some state (a selection) answer its window's keys.
final class SpotlightKeyRouter {
    var handler: (SpotlightKey) -> Bool = { _ in false }
}

extension Array where Element == SpotlightItem {
    /// ↩ on the selected row, ⌘1… on the other rows that do something, in order.
    func hint(_ index: Int, selection: Int) -> String? {
        guard indices.contains(index), self[index].action != nil else { return nil }
        let key = index == selection ? "↩" : {
            let number = self[...index].filter { $0.action != nil }.count
            return number <= 9 ? "⌘\(number)" : ""
        }()
        return [self[index].verb, key.isEmpty ? nil : key].compactMap { $0 }.joined(separator: "  ")
    }

    /// The nearest row with an action from `index` in direction `step`, or `index` when there is none.
    func move(from index: Int, by step: Int) -> Int {
        var next = index + step
        while indices.contains(next) {
            if self[next].action != nil { return next }
            next += step
        }
        return index
    }

    var firstActionable: Int { firstIndex { $0.action != nil } ?? 0 }

    /// Arrows, ↩ and ⌘1… for a list. Returns true when the key was used.
    func handle(_ key: SpotlightKey, selection: inout Int) -> Bool {
        switch key {
        case .up, .down:
            guard contains(where: { $0.action != nil }) else { return false }
            if !indices.contains(selection) || self[selection].action == nil { selection = firstActionable }
            selection = move(from: selection, by: key == .down ? 1 : -1)
            return true
        case .enter:
            guard indices.contains(selection), let action = self[selection].action else { return false }
            action()
            return true
        case .command(let character):
            guard let number = Int(character), number >= 1 else { return false }
            let actionable = filter { $0.action != nil }
            guard actionable.indices.contains(number - 1) else { return false }
            actionable[number - 1].action?()
            return true
        case .escape, .typed, .backspace:
            return false
        }
    }
}

/// A panel's rows, scrolling once there are more than `visibleRows`: the next row peeks out below, and
/// the selection is kept in view. Offscreen renders show the first rows (scroll views can't be drawn there).
struct SpotlightScrollingItems: View {
    var items: [SpotlightItem]
    @Binding var selection: Int
    var visibleRows = 6
    /// A row to keep in view as it changes (the file being named now).
    var focus: Int? = nil
    @Environment(\.spotlightMockBackdrop) private var mock

    var body: some View {
        if items.count > visibleRows {
            if mock != nil {
                // Offscreen, the rows around the focus stand in for scrolling there.
                let start = min(max(0, (focus ?? 0) - visibleRows + 3), items.count - visibleRows)
                SpotlightItems(items: Array(items[start..<(start + visibleRows)]), selection: $selection)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) { SpotlightItems(items: items, selection: $selection) }
                    }
                    .scrollIndicators(.automatic)
                    .frame(height: (CGFloat(visibleRows) + 0.5) * Spot.rowHeight)
                    .onChange(of: selection) { withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo(selection) } }
                    .onChange(of: focus) {
                        guard let focus else { return }
                        withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(focus, anchor: .center) }
                    }
                }
            }
        } else {
            SpotlightItems(items: items, selection: $selection)
        }
    }
}

/// The rows of a panel, with section titles, hover selection and key hints.
struct SpotlightItems: View {
    var items: [SpotlightItem]
    @Binding var selection: Int

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            Group {
                if item.separatorAbove { SpotlightSeparator() }
                if let section = item.section { SpotlightSectionTitle(title: section) }
                row(item, index).id(index)
            }
            .spotlightTransition(.row)
        }
    }

    @ViewBuilder private func row(_ item: SpotlightItem, _ index: Int) -> some View {
        let row = SpotlightRow(title: item.title, detail: item.detail, hint: items.hint(index, selection: selection),
                               selected: item.action != nil && index == selection, action: item.action,
                               hover: item.action == nil ? nil : { selection = index }, label: item.label) {
                if let icon = item.icon {
                    icon
                } else if let image = item.image {
                    // An app's icon, at the optical size of the symbols in the other rows.
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: 26, height: 26).frame(width: 28)
                } else {
                    SpotlightSymbol(name: item.symbol, tint: item.tint)
                }
            } accessory: {
                EmptyView()
            }
        if let file = item.file {
            row.onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }.contextMenu { item.menu?() }
        } else {
            row.contextMenu { item.menu?() }
        }
    }
}

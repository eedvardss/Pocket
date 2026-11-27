import Cocoa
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
private struct SpotlightShadow<S: Shape>: View {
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
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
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
    init(symbol: String? = nil, width: CGFloat = Spot.width, panelBelow: Bool = true, @ViewBuilder center: () -> Center) {
        self.init(symbol: symbol, width: width, panelBelow: panelBelow, center: center, trailing: { EmptyView() })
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
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 30, weight: .regular))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.white, Color.green)
    }
}

// MARK: - Panel and rows

/// The rounded panel below the bar (or on its own).
struct SpotlightList<Content: View>: View {
    var width: CGFloat = Spot.width
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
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
    @ViewBuilder var icon: Icon
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 0) {
            icon
                .frame(width: Spot.labelColumn - Spot.iconColumn + 4, alignment: .leading)
                .padding(.leading, Spot.iconColumn - 4)
            VStack(alignment: .leading, spacing: 2) {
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
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.primary.opacity(0.13))
                    .padding(.horizontal, Spot.panelPadding)
                    .padding(.vertical, 1)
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
}

/// Grows and shrinks its window with the content, keeping the top edge where it is.
final class SpotlightHostingView<Content: View>: NSHostingView<Content> {
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.fitWindow() }
    }

    func fitWindow() {
        guard let window else { return }
        let size = fittingSize
        guard size.width > 0, size.height > 0, size != window.frame.size else { return }
        var frame = window.frame
        frame.origin.y = frame.maxY - size.height
        frame.origin.x = frame.midX - size.width / 2
        frame.size = size
        window.setFrame(frame, display: true)
    }
}

/// The controller of every Spotlight-style Pocket window: hosts the content with room for its shadow,
/// places it where Spotlight sits, routes keys, closes on Esc and (optionally) when you click elsewhere.
@MainActor
class SpotlightPanel: NSWindowController, NSWindowDelegate {
    /// Closes when Pocket stops being the active app, as Spotlight does. Off for tools whose results you
    /// keep looking at while working elsewhere.
    let closesWhenInactive: Bool
    /// Offered every key press first; return true when handled.
    var onKey: (SpotlightKey) -> Bool = { _ in false }
    /// Called whenever the window closes (Esc, clicking elsewhere, or `close()`).
    var onClose: () -> Void = {}
    private var monitor: Any?
    private var placed = false

    init<Content: View>(_ content: Content, closesWhenInactive: Bool = true) {
        self.closesWhenInactive = closesWhenInactive
        let hosting = SpotlightHostingView(rootView: content.padding(Spot.shadowInsets))
        hosting.sizingOptions = [.intrinsicContentSize]
        let window = SpotlightWindow(size: hosting.fittingSize)
        window.contentView = hosting
        window.level = closesWhenInactive ? .floating : .normal
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Panels are created in code") }

    var isVisible: Bool { window?.isVisible ?? false }

    func present() {
        guard let window else { return }
        (window.contentView as? any SpotlightFitting)?.fit()
        if !placed {
            placeLikeSpotlight()
            placed = true
        }
        // A menu bar app isn't frontmost when its menu is used, so it must take focus explicitly.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        startKeys()
    }

    /// Centred, a fifth of the way down the screen, where Spotlight appears.
    private func placeLikeSpotlight() {
        guard let window, let screen = NSScreen.main ?? window.screen else { return }
        let visible = screen.frame
        let size = window.frame.size
        let top = visible.maxY - visible.height * 0.2 + Spot.shadowInsets.top
        window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: top - size.height))
    }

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
        case (_, .command): key = event.charactersIgnoringModifiers.map { .command($0.lowercased()) }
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

    func windowWillClose(_ notification: Notification) {
        stopKeys()
        onClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        // A sheet or dialog of our own (choosing a folder) doesn't count as clicking elsewhere.
        guard closesWhenInactive, window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !window.isKeyWindow, NSApp.modalWindow == nil,
                  !(NSApp.keyWindow is NSOpenPanel) else { return }
            self.close()
        }
    }
}

@MainActor
protocol SpotlightFitting { func fit() }

extension SpotlightHostingView: SpotlightFitting {
    func fit() { fitWindow() }
}

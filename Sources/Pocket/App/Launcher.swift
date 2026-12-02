import Cocoa
import SwiftUI

/// What clicking Pocket's menu bar icon shows: every tool as a row, numbered ⌘1…, in a small glass menu
/// hanging from the icon.
@MainActor
final class LauncherModel: ObservableObject {
    struct Item: Identifiable {
        var id: String { title }
        var symbol: String
        var title: String
        /// Replaces the ⌘ number.
        var hint: String? = nil
        /// A switch (Clean Copied Text): choosing it flips it and the menu stays open.
        var isToggle = false
        var action: () -> Void
    }

    @Published var selection = 0
    @Published var cleanTextOn = false
    @Published var cleanLinksOn = false
    @Published var lyricsOn = false
    var tools: [Item] = []
    var switches: [Item] = []
    var quit: () -> Void = {}
    /// Closes the menu: after choosing anything but a switch.
    var close: () -> Void = {}

    var items: [Item] { tools + switches }

    /// Runs a row: a tool opens (and the menu closes first); a switch flips in place.
    func run(_ item: Item) {
        if !item.isToggle { close() }
        item.action()
    }

    func refresh(cleanText: Bool, lyrics: Bool) {
        cleanTextOn = cleanText
        lyricsOn = lyrics
        selection = 0
    }

    func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .up:
            selection = max(0, selection - 1)
        case .down:
            selection = min(items.count - 1, selection + 1)
        case .enter:
            guard items.indices.contains(selection) else { return false }
            run(items[selection])
        case .command("q"):
            quit()
        case .command(let character):
            guard let number = Int(character), items.indices.contains(number - 1) else { return false }
            run(items[number - 1])
        case .escape:
            return false
        }
        return true
    }
}

/// A menu's measurements, close to a native macOS menu: the launcher is a dropdown, not a Spotlight panel.
enum MenuMetrics {
    static let minimumWidth: CGFloat = 220
    static let rowHeight: CGFloat = 26
    static let font: CGFloat = 13
    static let symbol: CGFloat = 14
    static let symbolColumn: CGFloat = 18
    /// Between the glass edge and a row's selection.
    static let inset: CGFloat = 6
    /// Inside the selection, before the symbol and after the hint.
    static let rowPadding: CGFloat = 8
    static let cornerRadius: CGFloat = 11
    static let selectionRadius: CGFloat = 6
    /// The trailing column, wide enough for ⌘9, ⌘Q, ↩, On and Off, so the menu never changes width.
    static let hintColumn: CGFloat = 30
}

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    @Namespace private var selection

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.tools.enumerated()), id: \.element.id) { index, item in row(item, index) }
            Rectangle()
                .fill(.primary.opacity(0.12))
                .frame(height: 1)
                .padding(.horizontal, MenuMetrics.rowPadding)
                .padding(.vertical, 4)
            ForEach(Array(model.switches.enumerated()), id: \.element.id) { offset, item in row(item, model.tools.count + offset) }
        }
        .padding(MenuMetrics.inset)
        // As wide as the longest label and its shortcut need, never narrower than a menu.
        .frame(minWidth: MenuMetrics.minimumWidth)
        .fixedSize()
        .spotlightSurface(cornerRadius: MenuMetrics.cornerRadius, depth: .tight)
        .spotlightMotion(model.selection)
    }

    /// What the trailing column shows. A switch shows its state there, on or off, so nothing moves when
    /// it's switched; other rows show ↩ when selected, else their shortcut.
    private func trailing(_ item: LauncherModel.Item, index: Int, selected: Bool) -> String {
        if item.title == "Clean Copied Text" {
            return model.cleanTextOn ? "On" : "Off"
        }
        if item.title == "Clean Copied Links" {
            return model.cleanLinksOn ? "On" : "Off"
        }
        if selected { return "↩" }
        if let hint = item.hint { return hint }
        if index < 9 { return "⌘" + String(index + 1) }
        return ""
    }

    private func row(_ item: LauncherModel.Item, _ index: Int) -> some View {
        let selected = index == model.selection
        return HStack(spacing: 0) {
            Image(systemName: item.symbol)
                .font(.system(size: MenuMetrics.symbol))
                .frame(width: MenuMetrics.symbolColumn)
                .padding(.trailing, 8)
            Text(item.title)
                .font(.system(size: MenuMetrics.font))
                .lineLimit(1)
            Spacer(minLength: 24)
            Text(trailing(item, index: index, selected: selected))
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.15), value: model.cleanTextOn)
                .animation(.easeInOut(duration: 0.15), value: model.cleanLinksOn)
                .font(.system(size: MenuMetrics.font))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: MenuMetrics.hintColumn, alignment: .trailing)
        }
        .padding(.horizontal, MenuMetrics.rowPadding)
        .frame(height: MenuMetrics.rowHeight)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: MenuMetrics.selectionRadius, style: .continuous).fill(.primary.opacity(0.14))
                    .matchedGeometryEffect(id: "selection", in: selection)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.run(item) }
        .onHover { if $0 { model.selection = index } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.run(item) }
    }
}

final class LauncherPanel: SpotlightPanel {
    let model: LauncherModel
    weak var statusButton: NSStatusBarButton?

    init(model: LauncherModel) {
        self.model = model
        super.init(LauncherView(model: model))
        placesEachTime = true
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
    }

    /// Gap between the bottom of the menu bar and the menu's glass, as for a native menu.
    static let gapBelowMenuBar: CGFloat = 5

    /// Hangs just below the menu bar, its left edge under the icon, kept on screen.
    override func place(_ window: NSWindow) {
        guard let button = statusButton, let buttonWindow = button.window, let screen = buttonWindow.screen ?? NSScreen.main else {
            return super.place(window)
        }
        let icon = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        // The status item's window spans the menu bar, whatever its height (taller with a notch).
        window.setFrame(Self.frame(icon: icon, menuBarBottom: buttonWindow.frame.minY, natural: naturalSize, screen: screen.frame),
                        display: false)
    }

    /// The window's frame for a menu whose glass top sits `gapBelowMenuBar` under the menu bar and whose
    /// left edge lines up with the icon (moved left when it would run off the screen's right edge).
    static func frame(icon: NSRect, menuBarBottom: CGFloat, natural: NSSize, screen: NSRect) -> NSRect {
        let insets = Spot.shadowInsets
        let glassWidth = natural.width - insets.leading - insets.trailing
        let glassX = min(max(icon.minX, screen.minX + 6), screen.maxX - glassWidth - 6)
        let glassTop = menuBarBottom - gapBelowMenuBar
        let top = glassTop + insets.top
        let height = natural.height
        return NSRect(x: glassX - insets.leading, y: top - height, width: natural.width, height: height)
    }
}

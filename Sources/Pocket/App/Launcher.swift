import Cocoa
import SwiftUI

/// What clicking Pocket's menu bar icon shows: every tool as a row, numbered ⌘1…, in a small glass menu
/// hanging from the icon. Typing finds a tool by name or by what it's for ("zip", "colour", "clock").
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
    /// What's been typed to find a tool.
    @Published var query = ""
    static let longestQuery = 18
    @Published var cleanTextOn = false
    @Published var cleanLinksOn = false
    @Published var lyricsOn = false
    var tools: [Item] = []
    var switches: [Item] = []
    var quit: () -> Void = {}
    /// Closes the menu: after choosing anything but a switch.
    var close: () -> Void = {}

    var items: [Item] { tools + switches }

    /// Other words people use for each tool.
    static let keywords: [String: [String]] = [
        "Download": ["youtube", "video", "instagram", "save", "link"],
        "Blackout": ["redact", "hide", "black out", "censor"],
        "Convert": ["format", "change", "mp4", "png", "jpg", "heic"],
        "Compress": ["zip", "smaller", "shrink", "reduce", "size", "archive"],
        "Sketch": ["draw", "whiteboard", "diagram", "notes"],
        "Lyrics": ["spotify", "song", "music"],
        "Speed Test": ["internet", "wifi", "network", "bandwidth"],
        "Mac Check": ["slow", "hot", "fan", "disk", "space", "battery", "cpu"],
        "Screenshots": ["screen", "capture", "rename"],
        "Photo Editor": ["edit", "picture", "image", "crop", "filter", "adjust"],
        "Beautify": ["screenshot", "pretty", "mockup", "frame", "share", "backdrop", "gradient", "shadow"],
        "PDF": ["merge", "split", "pages", "document", "sign", "watermark", "ocr", "scan"],
        "Remove Background": ["cutout", "cut out", "subject", "transparent", "lift"],
        "Color Picker": ["colour", "eyedropper", "hex", "rgb", "palette"],
        "Time Zones": ["clock", "time", "city", "world", "convert time"],
        "Lock Keyboard": ["clean", "wipe", "keys"],
        "Clean Copied Text": ["plain", "formatting", "paste"],
        "Clean Copied Links": ["tracking", "utm", "url"],
        "Quit Pocket": ["exit", "close"],
    ]

    /// How well an item matches what's typed: lower is better, nil when it doesn't. A letter or two only
    /// matches the start of a name or one of its words, so the first keystroke doesn't match everything.
    func score(_ item: Item, _ typed: String) -> Int? {
        let title = item.title.lowercased()
        if title.hasPrefix(typed) { return 0 }
        if title.split(separator: " ").contains(where: { $0.hasPrefix(typed) }) { return 1 }
        if typed.count >= 2, (Self.keywords[item.title] ?? []).contains(where: { $0.hasPrefix(typed) }) { return 2 }
        if typed.count >= 3, title.contains(typed) { return 3 }
        return nil
    }

    private func matching(_ list: [Item]) -> [Item] {
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { return list }
        var found: [(item: Item, score: Int, index: Int)] = []
        for (index, item) in list.enumerated() {
            if let score = score(item, typed) { found.append((item, score, index)) }
        }
        found.sort { ($0.score, $0.index) < ($1.score, $1.index) }
        return found.map(\.item)
    }

    /// The rows shown: everything, or what matches the search, best first.
    var shownTools: [Item] { matching(tools) }
    var shownSwitches: [Item] { matching(switches) }
    var shown: [Item] { shownTools + shownSwitches }
    /// Runs a row: a tool opens (and the menu closes first); a switch flips in place.
    func run(_ item: Item) {
        if !item.isToggle { close() }
        item.action()
    }

    func refresh(cleanText: Bool, lyrics: Bool) {
        cleanTextOn = cleanText
        lyricsOn = lyrics
        selection = 0
        query = ""
    }

    func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .up:
            selection = max(0, selection - 1)
        case .down:
            selection = min(max(0, shown.count - 1), selection + 1)
        case .enter:
            guard shown.indices.contains(selection) else { return false }
            run(shown[selection])
        case .command("q"):
            quit()
        case .command(let character):
            guard let number = Int(character), items.indices.contains(number - 1) else { return false }
            run(items[number - 1])
        case .typed(let text):
            // A leading space is nothing to search for.
            guard !(query.isEmpty && text.trimmingCharacters(in: .whitespaces).isEmpty) else { return true }
            // Nothing is found by a longer search, and the menu shouldn't grow to show one.
            guard query.count + text.count <= LauncherModel.longestQuery else { return true }
            query += text
            selection = 0
        case .backspace:
            guard !query.isEmpty else { return true }
            query.removeLast()
            selection = 0
        case .escape:
            // Esc clears a search first, then closes.
            guard !query.isEmpty else { return false }
            query = ""
            selection = 0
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
        let tools = model.shownTools, switches = model.shownSwitches
        ZStack(alignment: .top) {
            // Every row, unseen and flat, so the menu keeps its width while a search narrows the rows.
            VStack(spacing: 0) { ForEach(model.items) { row($0, -1) } }
                .frame(height: 0)
                .hidden()
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                if !model.query.isEmpty {
                    searchRow
                    if tools.isEmpty && switches.isEmpty {
                        Text("No matches")
                            .font(.system(size: MenuMetrics.font))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, MenuMetrics.rowPadding)
                            .frame(height: MenuMetrics.rowHeight)
                    }
                }
                ForEach(Array(tools.enumerated()), id: \.element.id) { index, item in row(item, index) }
                if !tools.isEmpty && !switches.isEmpty {
                    Rectangle()
                        .fill(.primary.opacity(0.12))
                        .frame(height: 1)
                        .padding(.horizontal, MenuMetrics.rowPadding)
                        .padding(.vertical, 4)
                }
                ForEach(Array(switches.enumerated()), id: \.element.id) { offset, item in row(item, tools.count + offset) }
            }
        }
        .padding(MenuMetrics.inset)
        // As wide as the longest label and its shortcut need, never narrower than a menu.
        .frame(minWidth: MenuMetrics.minimumWidth)
        .fixedSize()
        .spotlightSurface(cornerRadius: MenuMetrics.cornerRadius, depth: .tight)
        .spotlightMotion(model.selection)
    }

    /// What's been typed, with a caret, above the matching rows.
    private var searchRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: MenuMetrics.symbol - 2))
                .foregroundStyle(.secondary)
                .frame(width: MenuMetrics.symbolColumn)
                .padding(.trailing, 2)
            Text(model.query)
                .font(.system(size: MenuMetrics.font))
                .lineLimit(1)
            RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 2, height: 15)
                .padding(.leading, -5)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MenuMetrics.rowPadding)
        .frame(height: MenuMetrics.rowHeight)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Searching for \(model.query)")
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
        // ⌘ numbers follow the full list, so they stay the same while searching.
        guard let number = model.items.firstIndex(where: { $0.id == item.id }), number < 9 else { return "" }
        return "⌘" + String(number + 1)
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

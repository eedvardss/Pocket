import Cocoa
import SwiftUI

/// What clicking Pocket's menu bar icon shows: every tool as a Spotlight row, numbered ⌘1…, in a glass
/// panel hanging from the icon.
@MainActor
final class LauncherModel: ObservableObject {
    struct Item: Identifiable {
        var id: String { title }
        var symbol: String
        var title: String
        /// Replaces the ⌘ number.
        var hint: String? = nil
        var action: () -> Void
    }

    @Published var selection = 0
    @Published var cleanTextOn = false
    @Published var lyricsOn = false
    var tools: [Item] = []
    var switches: [Item] = []
    var quit: () -> Void = {}

    var items: [Item] { tools + switches }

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
            items[selection].action()
        case .command("q"):
            quit()
        case .command(let character):
            guard let number = Int(character), items.indices.contains(number - 1) else { return false }
            items[number - 1].action()
        case .escape:
            return false
        }
        return true
    }
}

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    static let width: CGFloat = 340

    var body: some View {
        SpotlightList(width: Self.width) {
            ForEach(Array(model.tools.enumerated()), id: \.element.id) { index, item in row(item, index) }
            SpotlightSeparator()
            ForEach(Array(model.switches.enumerated()), id: \.element.id) { offset, item in row(item, model.tools.count + offset) }
        }
    }

    private func row(_ item: LauncherModel.Item, _ index: Int) -> some View {
        let on = item.title == "Clean Copied Text" ? model.cleanTextOn : item.title == "Lyrics" ? model.lyricsOn : false
        return SpotlightRow(symbol: item.symbol, title: item.title, detail: on ? "On" : nil, hint: index == model.selection ? "↩" : item.hint ?? (index < 9 ? "⌘\(index + 1)" : nil),
                            selected: index == model.selection, action: item.action, hover: { model.selection = index })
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

    /// Hangs just below the menu bar icon, kept on screen.
    override func place(_ window: NSWindow) {
        guard let button = statusButton, let buttonWindow = button.window, let screen = buttonWindow.screen ?? NSScreen.main else {
            return super.place(window)
        }
        let icon = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = window.frame.size
        let glassWidth = LauncherView.width
        var glassX = icon.midX - glassWidth / 2
        glassX = min(max(glassX, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - glassWidth - 8)
        let glassTop = icon.minY - 6
        window.setFrameOrigin(NSPoint(x: glassX - Spot.shadowInsets.leading, y: glassTop + Spot.shadowInsets.top - size.height))
    }
}

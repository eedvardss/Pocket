import Cocoa
import PocketCore
import SwiftUI

@MainActor
final class ColorPickerModel: ObservableObject {
    let history: ColorHistory
    let watcher: CopiedColorWatcher
    @Published private(set) var color: ColorValue
    @Published var text: String
    @Published var selection = 0
    /// The row whose value was just copied.
    @Published private(set) var copied: String?

    init(history: ColorHistory, watcher: CopiedColorWatcher) {
        self.history = history
        self.watcher = watcher
        let start = history.picked.first?.color ?? ColorValue(r: 0.04, g: 0.52, b: 1)
        color = start
        text = start.hex
    }

    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    var formats: [(name: String, value: String)] {
        [("HEX", color.hex), ("RGB", color.rgb), ("HSL", color.hsl), ("OKLCH", color.oklch), ("SwiftUI", color.swiftUI)]
    }

    /// "4.6:1 on white (AA) · 4.5:1 on black (AA)".
    var contrast: String {
        func grade(_ ratio: Double) -> String { ratio >= 7 ? "AAA" : ratio >= 4.5 ? "AA" : ratio >= 3 ? "AA large" : "fails" }
        let white = color.contrast(with: ColorValue(r: 1, g: 1, b: 1)), black = color.contrast(with: ColorValue(r: 0, g: 0, b: 0))
        return String(format: "%.1f:1 on white (%@) · %.1f:1 on black (%@)", white, grade(white), black, grade(black))
    }

    var items: [SpotlightItem] {
        var items = [SpotlightItem(id: "pick", symbol: "eyedropper", title: "Pick from Screen", detail: "copies its HEX",
                                   action: { [weak self] in self?.pick() })]
        for (index, format) in formats.enumerated() {
            let id = "format-" + format.name
            items.append(SpotlightItem(
                id: id, symbol: "doc.on.doc",
                label: AnyView(CodeRow(name: format.name, value: copied == id ? "Copied" : format.value)),
                title: format.name, detail: format.value, section: index == 0 ? "Copy as" : nil,
                action: { [weak self] in self?.copy(format.value, row: id) }))
        }
        items.append(SpotlightItem(id: "contrast", symbol: "circle.lefthalf.filled", title: "Contrast", detail: contrast))
        // Copied colours first: their codes are what you came back for.
        if !watcher.canRead {
            items.append(SpotlightItem(id: "allow", symbol: "lock.open", title: "Collect Copied Colours",
                                       detail: "allow Pocket in Paste from Other Apps", section: "Copied",
                                       action: { Self.openPasteSettings() }))
        }
        for (index, entry) in history.copied.enumerated() {
            items.append(historyItem(entry, section: index == 0 && watcher.canRead ? "Copied" : nil))
        }
        for (index, entry) in history.picked.enumerated() {
            items.append(historyItem(entry, section: index == 0 ? "Picked" : nil))
        }
        return items
    }

    private func historyItem(_ entry: ColorEntry, section: String?) -> SpotlightItem {
        let detail = entry.copied && entry.code.uppercased() != entry.color.hex ? "\(entry.color.hex) · \(Self.relative(entry.date))"
                                                                           : Self.relative(entry.date)
        let id = entry.id.uuidString
        return SpotlightItem(
            id: id, symbol: "circle.fill", icon: AnyView(Swatch(color: entry.color, size: 24)),
            label: AnyView(CodeRow(name: copied == id ? "Copied" : entry.code, value: detail, monospaced: true)),
            title: entry.code, detail: detail, section: section,
            menu: { [weak self] in AnyView(Group {
                Button("Copy “\(entry.code)”") { self?.copy(entry.code, row: id) }
                Button("Copy \(entry.color.hex)") { self?.copy(entry.color.hex, row: id) }
                Divider()
                Button("Remove") { self?.history.remove(entry); self?.objectWillChange.send() }
                Button(entry.copied ? "Clear Copied Colours" : "Clear Picked Colours") {
                    self?.history.clear(copied: entry.copied)
                    self?.objectWillChange.send()
                }
            }) },
            action: { [weak self] in self?.show(entry.color) })
    }

    static func openPasteSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") { NSWorkspace.shared.open(url) }
    }

    func show(_ color: ColorValue) {
        self.color = color
        text = color.hex
    }

    /// A colour typed or pasted into the bar.
    func typed(_ value: String) {
        if let parsed = ColorValue.parse(value) { color = parsed }
    }

    func pick() {
        ScreenColorSampler.pick { [weak self] picked in
            guard let self, let picked, let value = ColorValue(picked) else { return }
            show(value)
            history.add(ColorEntry(color: value, code: value.hex, copied: false))
            copy(value.hex, row: "format-HEX")
            selection = 1
        }
    }

    func copy(_ value: String, row: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        watcher.ownChanges.insert(NSPasteboard.general.changeCount)
        copied = row
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.copied == row { self?.copied = nil }
        }
    }

    func handle(_ key: SpotlightKey) -> Bool {
        switch key {
        case .command("p"):
            pick()
            return true
        case .command("c"):
            // Text selected in the field is copied as usual.
            if let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.selectedRange().length > 0 { return false }
            copy(color.hex, row: "format-HEX")
            return true
        default:
            var selected = selection
            let used = items.handle(key, selection: &selected)
            selection = selected
            return used
        }
    }
}

/// A round colour sample with a hairline so white and black both show.
struct Swatch: View {
    var color: ColorValue
    var size: CGFloat

    var body: some View {
        Circle()
            .fill(Color(nsColor: color.nsColor))
            .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1))
            .frame(width: size, height: size)
            .frame(width: 28)
    }
}

/// A format's name and its code, the code in monospaced digits.
struct CodeRow: View {
    var name: String
    var value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name)
                .font(.system(size: Spot.rowFont, design: monospaced ? .monospaced : .default))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: monospaced ? 0 : 80, alignment: .leading)
            Text(value)
                .font(.system(size: Spot.detailFont + (monospaced ? 0 : 1), design: monospaced ? .default : .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

/// Color Picker as Spotlight: the colour in the bar (type or paste any code), its codes to copy, and the
/// colours you've picked and copied.
struct ColorPickerView: View {
    @ObservedObject var model: ColorPickerModel
    @ObservedObject var history: ColorHistory
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: nil) {
                HStack(spacing: 14) {
                    Swatch(color: model.color, size: 30)
                    SpotlightField(placeholder: "#FF8800, rgb(…), hsl(…)", text: $model.text, focused: $focused)
                        .onChange(of: model.text) { model.typed(model.text) }
                }
            } trailing: {
                SpotlightBarButton(symbol: "eyedropper.full", help: "Pick a colour from the screen (⌘P)") { model.pick() }
            }
            SpotlightList {
                SpotlightScrollingItems(items: model.items, selection: $model.selection, visibleRows: 12)
            }
        }
        .spotlightMotion(model.selection)
        .spotlightMotion(history.picked.count + history.copied.count)
        .onAppear { focused = true }
    }
}

final class ColorPickerPanel: SpotlightPanel {
    let model: ColorPickerModel

    init(history: ColorHistory, watcher: CopiedColorWatcher) {
        model = ColorPickerModel(history: history, watcher: watcher)
        super.init(ColorPickerView(model: model, history: history))
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
    }

    override func present() {
        // Catch anything copied just now.
        model.watcher.check()
        super.present()
    }
}

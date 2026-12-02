import Cocoa
import SwiftUI
import UniformTypeIdentifiers

/// Anything the menu can show.
@MainActor
protocol PocketWindow: AnyObject {
    func present()
}

extension Panel: PocketWindow {}
extension SpotlightPanel: PocketWindow {}

/// A utility window hosting a SwiftUI view. Every Pocket feature window is one of these.
@MainActor
class Panel: NSWindowController {
    enum Background {
        /// The standard window background.
        case window
        /// A Liquid Glass surface filling the whole window, title bar included.
        case glass(cornerRadius: CGFloat)
    }

    init(title: String, size: NSSize, resizable: Bool, background: Background = .window) {
        var style: NSWindow.StyleMask = [.titled, .closable]
        if resizable { style.insert(.resizable) }
        if case .glass = background { style.insert(.fullSizeContentView) }

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.hidesOnDeactivate = true

        if case .glass(let radius) = background {
            window.isOpaque = false
            window.backgroundColor = .clear
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
            glass.style = .regular
            glass.cornerRadius = radius
            window.contentView = glass
        }
        super.init(window: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Panels are created in code") }

    /// Installs `view` as the window's content, inside the glass surface if there is one.
    func setContent(_ view: NSView) {
        guard let window else { return }
        if let glass = window.contentView as? NSGlassEffectView {
            glass.contentView = view
        } else {
            window.contentView = view
        }
    }

    func present() {
        showWindow(nil)
        // A menu bar app isn't frontmost when its menu is used, so it must take focus explicitly.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// A hosting view that doesn't resize its window to fit the SwiftUI content, but does
/// keep the window from shrinking below the content's declared minimum (`.frame(minWidth:)`).
/// Setting `contentMinSize` directly doesn't stick: the hosting view resets it on updates.
@MainActor
func host<Content: View>(_ view: Content, enforceMinimumSize: Bool = true) -> NSHostingView<Content> {
    let hosting = NSHostingView(rootView: view)
    hosting.sizingOptions = enforceMinimumSize ? [.minSize] : []
    return hosting
}

// MARK: - Small shared helpers

@MainActor
enum Dialogs {
    static func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t finish"
        alert.informativeText = describe(error)
        alert.runModal()
    }

    static func pickFile(types: [UTType]? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let types { panel.allowedContentTypes = types }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

/// A readable message for any error, including the detail of JavaScript exceptions.
func describe(_ error: Error) -> String {
    let info = (error as NSError).userInfo
    if let message = info["WKJavaScriptExceptionMessage"] as? String {
        return message.replacingOccurrences(of: "Error: ", with: "")
    }
    return error.localizedDescription
}

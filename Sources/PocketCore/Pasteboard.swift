import AppKit

/// What Blackout can open from the clipboard.
public enum PastedDocument: Equatable {
    case file(URL)
    case data(Data)
    case link(URL)

    /// Prefers a copied file, then PDF, then image data, then an http(s) link.
    public static func read(from board: NSPasteboard) -> PastedDocument? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL], let url = urls.first {
            return .file(url)
        }
        if let pdf = board.data(forType: .pdf) {
            return .data(pdf)
        }
        if let png = board.data(forType: .png) {
            return .data(png)
        }
        if let tiff = board.data(forType: .tiff) {
            return .data(tiff)
        }
        if let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation {
            return .data(tiff)
        }
        let text = (board.string(forType: .URL) ?? board.string(forType: .string) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            return .link(url)
        }
        return nil
    }
}

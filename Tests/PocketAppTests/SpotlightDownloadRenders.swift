import AppKit
import CoreImage
import SwiftUI
import XCTest
@testable import Pocket

/// Renders the Spotlight-style Download design entirely offscreen with ImageRenderer: no window is ever
/// created, ordered in or captured. The system's behind-window blur only exists on screen, so the glass is
/// composited here from a Core Image blurred copy of the scene behind it (a real macOS wallpaper, plus an
/// app window drawn in SwiftUI), with the same tint, rim and shadow the real surfaces use.
/// Runs only with POCKET_DESIGN_OUT set to the output folder. Synthetic states only.
@MainActor
final class SpotlightDownloadRenders: XCTestCase {
    static let item = SpotlightDownloadItem(url: "https://www.youtube.com/watch?v=Bunny42GardenX", title: "Baby bunnies exploring the garden",
                                            fileName: "Baby bunnies exploring the garden.mp4", source: "YouTube")
    static let recents = [
        SpotlightRecent(symbol: "film", title: "Garden timelapse, spring", detail: "YouTube · 48 MB · Yesterday"),
        SpotlightRecent(symbol: "photo.on.rectangle", title: "Three photos from a post", detail: "Instagram · Monday"),
        SpotlightRecent(symbol: "film", title: "Keynote highlights in 10 minutes", detail: "YouTube · 112 MB"),
        SpotlightRecent(symbol: "waveform", title: "Lecture recording", detail: "X · 18 MB"),
    ]
    static let states: [(String, SpotlightDownloadState)] = [
        ("1 empty", .empty(clipboardLink: "https://youtu.be/Bunny42GardenX")),
        ("2 pasted", .pasted(item)),
        ("3 downloading", .downloading(item, progress: 0.38)),
        ("4 done", .done(item)),
    ]
    static let canvas = CGSize(width: 960, height: 720)
    static var wallpapers: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.mobileAssetDesktop")
    }

    /// This process's windows that are on screen (there must never be any).
    static func onScreenWindows() -> Int {
        let pid = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.count
    }

    func testRenderOffscreen() throws {
        guard let out = ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] else { throw XCTSkip("set POCKET_DESIGN_OUT") }
        let folder = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(Self.onScreenWindows(), 0)
        let darkWallpaper = try XCTUnwrap(NSImage(contentsOf: Self.wallpapers.appendingPathComponent("Big Sur.heic")))
        let lightWallpaper = NSImage(contentsOf: Self.wallpapers.appendingPathComponent("Iridescence.heic")) ?? darkWallpaper

        for (name, state) in Self.states {
            try render(state, wallpaper: darkWallpaper, dark: true, to: folder.appendingPathComponent("\(name), dark.png"))
            XCTAssertEqual(Self.onScreenWindows(), 0, "nothing may appear on screen")
        }
        try render(Self.states[1].1, wallpaper: lightWallpaper, dark: false, to: folder.appendingPathComponent("2 pasted, light.png"))
        try render(Self.states[0].1, wallpaper: darkWallpaper, dark: true, appWindow: false,
                   to: folder.appendingPathComponent("1 empty, dark, over the wallpaper.png"))
        if let reference = ProcessInfo.processInfo.environment["POCKET_SPOTLIGHT_REFERENCE"] {
            try sideBySide(reference: URL(fileURLWithPath: reference), ours: folder.appendingPathComponent("1 empty, dark.png"),
                           to: folder.appendingPathComponent("0 side by side with Spotlight.png"))
        }
        XCTAssertEqual(Self.onScreenWindows(), 0)
        XCTAssertTrue(NSApp?.windows.filter(\.isVisible).isEmpty ?? true, "no window was even created visible")
    }

    // MARK: Rendering

    private func render(_ state: SpotlightDownloadState, wallpaper: NSImage, dark: Bool, appWindow: Bool = true, to url: URL) throws {
        let scheme: ColorScheme = dark ? .dark : .light
        let backdrop = Backdrop(wallpaper: wallpaper, dark: dark, appWindow: appWindow)
            .frame(width: Self.canvas.width, height: Self.canvas.height)
            .environment(\.colorScheme, scheme)
        let behind = try XCTUnwrap(Self.image(backdrop))
        let blurred = try XCTUnwrap(Self.blur(behind, dark: dark))

        let mock = SpotlightMockBackdrop(blurred: Image(decorative: blurred, scale: 2), size: Self.canvas)
        let scene = ZStack(alignment: .top) {
            Image(decorative: behind, scale: 2)
            SpotlightDownloadView(state: state, recents: Self.recents)
                .padding(.top, 70)
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .top)
        .coordinateSpace(name: "spotlightCanvas")
        .environment(\.spotlightMockBackdrop, mock)
        .environment(\.colorScheme, scheme)
        let image = try XCTUnwrap(Self.image(scene))
        let rep = NSBitmapImageRep(cgImage: image)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    static func image<V: View>(_ view: V) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage
    }

    /// What Spotlight's behind-window material does to the scene: a large blur and a little extra saturation.
    static func blur(_ image: CGImage, dark: Bool) -> CGImage? {
        let input = CIImage(cgImage: image)
        let blurred = input.clampedToExtent()
            .applyingGaussianBlur(sigma: 34)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5, kCIInputBrightnessKey: dark ? 0 : 0.03])
            .cropped(to: input.extent)
        return CIContext().createCGImage(blurred, from: input.extent)
    }

    /// Spotlight's screenshot and ours next to each other at 100%.
    private func sideBySide(reference: URL, ours: URL, to url: URL) throws {
        let left = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: reference)))
        let right = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: ours)))
        let gap = 60, label = 90
        let width = left.pixelsWide + right.pixelsWide + gap * 3
        let height = max(left.pixelsHigh, right.pixelsHigh) + label + gap
        let canvas = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        NSColor(white: 0.06, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: NSColor.white]
        ("macOS 27 Spotlight (screenshot)" as NSString).draw(at: NSPoint(x: gap, y: height - 64), withAttributes: attributes)
        ("Pocket Download (design)" as NSString).draw(at: NSPoint(x: gap * 2 + left.pixelsWide, y: height - 64), withAttributes: attributes)
        left.draw(in: NSRect(x: gap, y: height - label - left.pixelsHigh, width: left.pixelsWide, height: left.pixelsHigh))
        right.draw(in: NSRect(x: gap * 2 + left.pixelsWide, y: height - label - right.pixelsHigh, width: right.pixelsWide, height: right.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(canvas.representation(using: .png, properties: [:])).write(to: url)
    }
}

/// What's behind the panel: a real macOS wallpaper and, optionally, an app window with a document
/// (drawn in SwiftUI, like a TextEdit window).
private struct Backdrop: View {
    let wallpaper: NSImage
    let dark: Bool
    let appWindow: Bool

    var body: some View {
        ZStack {
            Image(nsImage: wallpaper)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: SpotlightDownloadRenders.canvas.width, height: SpotlightDownloadRenders.canvas.height)
                .clipped()
            if appWindow { window.padding(.horizontal, 60).padding(.vertical, 40) }
        }
    }

    private var window: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)],
                        id: \.self) { color in
                    Circle().fill(color).frame(width: 12, height: 12)
                }
                Text("Garden notes")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 38)
            .background(dark ? Color(white: 0.17) : Color(white: 0.96))
            Rectangle().fill(Color.black.opacity(dark ? 0.6 : 0.1)).frame(height: 1)
            Text(Self.article)
                .font(.system(size: 15))
                .lineSpacing(5)
                .foregroundStyle(dark ? Color.white.opacity(0.88) : Color.black.opacity(0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(28)
                .background(dark ? Color(white: 0.12) : .white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(dark ? 0.12 : 0.5), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 14)
    }

    static let article = """
    Spring in the garden

    The first warm week brought everything out at once. The tulips along the fence opened on Tuesday, and by Thursday the apple tree was covered in white blossom. Early mornings are still cold, so the seedlings stay in the greenhouse for another week.

    Watering schedule
    Tomatoes and peppers every second day, herbs when the top of the soil is dry, the lawn only in the evening. The rain barrel was full after the weekend storm, which should last until the end of the month.

    Visitors
    A family of rabbits has moved in under the hedge. They come out around sunset, nibble the clover between the paving stones and disappear the moment the back door opens. We put a low net around the lettuce bed and left the clover for them.

    To do this week
    Turn the compost, tie up the climbing roses, sow a second row of carrots, and fix the gate latch before the wind gets it again.
    """
}

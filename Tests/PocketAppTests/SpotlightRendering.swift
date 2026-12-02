import AppKit
import CoreImage
import SwiftUI
import XCTest
@testable import Pocket

/// Renders Pocket's Spotlight-style windows entirely offscreen with ImageRenderer: no window is ever
/// created, ordered in or captured. The system's behind-window blur only exists on screen, so the glass is
/// composited from a Core Image blurred copy of the scene behind it (a real macOS wallpaper, plus an app
/// window drawn in SwiftUI), with the same tint, rim and shadow the real surfaces use.
///
/// Design renders run only with POCKET_DESIGN_OUT set to the output folder; each tool writes to its own
/// subfolder there. Synthetic content only.
@MainActor
enum SpotlightRendering {
    nonisolated static let canvas = CGSize(width: 960, height: 720)

    enum Scene {
        /// A document window over the wallpaper, as most of the time.
        case appWindow
        /// Just the wallpaper.
        case wallpaper
        /// A plain, original backdrop of soft colour (no wallpaper, no window), for the README.
        case studio
    }

    /// The folder for one tool's renders, or nil when design renders aren't asked for.
    static func folder(_ tool: String) throws -> URL? {
        guard let root = ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] else { return nil }
        let folder = URL(fileURLWithPath: root).appendingPathComponent(tool)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// This process's windows that are on screen (there must never be any).
    static func onScreenWindows() -> Int {
        let pid = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.count
    }

    static func assertNothingOnScreen(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(onScreenWindows(), 0, "nothing may appear on screen", file: file, line: line)
        XCTAssertTrue(NSApp?.windows.filter(\.isVisible).isEmpty ?? true, "no window may even be made visible", file: file, line: line)
    }

    private static var wallpapers: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.mobileAssetDesktop")
    }

    private static let darkWallpaper = NSImage(contentsOf: wallpapers.appendingPathComponent("Big Sur.heic"))
    private static let lightWallpaper = NSImage(contentsOf: wallpapers.appendingPathComponent("Iridescence.heic"))

    /// Renders `view` (glass and all) over a scene, its top edge `top` points down, to a 2x PNG.
    static func render<V: View>(_ view: V, dark: Bool, scene: Scene = .appWindow, canvas: CGSize = canvas, top: CGFloat = 70,
                                to url: URL) throws {
        let scheme: ColorScheme = dark ? .dark : .light
        let behind: CGImage
        if scene == .studio {
            behind = try XCTUnwrap(image(Studio(dark: dark, size: canvas).frame(width: canvas.width, height: canvas.height)))
        } else {
            let wallpaper = try XCTUnwrap(dark ? darkWallpaper : (lightWallpaper ?? darkWallpaper), "a macOS wallpaper to render over")
            let backdrop = Backdrop(wallpaper: wallpaper, dark: dark, appWindow: scene == .appWindow, size: canvas)
                .frame(width: canvas.width, height: canvas.height)
                .environment(\.colorScheme, scheme)
            behind = try XCTUnwrap(image(backdrop))
        }
        let blurred = try XCTUnwrap(blur(behind, dark: dark))

        let mock = SpotlightMockBackdrop(blurred: Image(decorative: blurred, scale: 2), size: canvas)
        let composed = ZStack(alignment: .top) {
            Image(decorative: behind, scale: 2)
            view.padding(.top, top)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        .clipped()
        .coordinateSpace(name: "spotlightCanvas")
        .environment(\.spotlightMockBackdrop, mock)
        .environment(\.colorScheme, scheme)
        let rendered = try XCTUnwrap(image(composed))
        try XCTUnwrap(NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:])).write(to: url)
    }

    /// The natural size of a view, measured offscreen.
    static func size<V: View>(_ view: V) -> CGSize {
        let renderer = ImageRenderer(content: view)
        return renderer.cgImage.map { CGSize(width: CGFloat($0.width) / renderer.scale, height: CGFloat($0.height) / renderer.scale) } ?? .zero
    }

    /// A 2x render as 8-bit sRGB. Without the conversion, content in a wider format (an app's icon) makes
    /// ImageRenderer produce an extended-range image whose PNG looks washed out in viewers.
    static func image<V: View>(_ view: V) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.colorMode = .nonLinear
        guard let image = renderer.cgImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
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

    /// The renders of one tool side by side at half size, with their names, on a dark sheet.
    static func overview(_ title: String, _ images: [(name: String, url: URL)], columns: Int = 2, to url: URL) throws {
        let reps = try images.map { try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: $0.url))) }
        let cellWidth = reps.map(\.pixelsWide).max() ?? 0, cellHeight = reps.map(\.pixelsHigh).max() ?? 0
        let scale = 0.5, gap = 48, label = 64, header = 110
        let tileWidth = Int(Double(cellWidth) * scale), tileHeight = Int(Double(cellHeight) * scale)
        let rows = (reps.count + columns - 1) / columns
        let width = gap + columns * (tileWidth + gap)
        let height = header + rows * (tileHeight + label + gap)
        let sheet = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
        NSColor(white: 0.06, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let titleStyle: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 44, weight: .bold), .foregroundColor: NSColor.white]
        let labelStyle: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26, weight: .medium),
                                                         .foregroundColor: NSColor(white: 0.75, alpha: 1)]
        (title as NSString).draw(at: NSPoint(x: gap, y: height - 80), withAttributes: titleStyle)
        for (index, rep) in reps.enumerated() {
            let column = index % columns, row = index / columns
            let x = gap + column * (tileWidth + gap)
            let top = height - header - row * (tileHeight + label + gap)
            (images[index].name as NSString).draw(at: NSPoint(x: x, y: top - 40), withAttributes: labelStyle)
            let w = Double(rep.pixelsWide) * scale, h = Double(rep.pixelsHigh) * scale
            rep.draw(in: NSRect(x: Double(x), y: Double(top - label) - h, width: w, height: h),
                     from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(sheet.representation(using: .png, properties: [:])).write(to: url)
    }

    /// The README's picture of a tool: just the tool, cropped close, on the studio backdrop. Written to
    /// POCKET_README_OUT/<file>.png when that's set.
    static func readme<V: View>(_ file: String, _ view: V, dark: Bool = true, margin: CGFloat = 44) throws {
        guard let root = ProcessInfo.processInfo.environment["POCKET_README_OUT"] else { return }
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let natural = size(view.environment(\.colorScheme, dark ? .dark : .light))
        let canvas = CGSize(width: ceil(natural.width + margin * 2), height: ceil(natural.height + margin * 2))
        try render(view, dark: dark, scene: .studio, canvas: canvas, top: margin,
                   to: URL(fileURLWithPath: root).appendingPathComponent("\(file).png"))
    }

    /// Renders each state dark (and the ones marked light, light), then the tool's Overview.png. States named in
    /// `readme` are also rendered for the README, under the file name given.
    static func renderTool(_ tool: String, states: [(name: String, light: Bool, view: AnyView)], scene: Scene = .appWindow,
                           canvas: CGSize = canvas, top: CGFloat = 70, readme: [String: String] = [:]) throws {
        for state in states {
            if let file = readme[state.name] { try self.readme(file, state.view) }
        }
        guard let folder = try folder(tool) else { return }
        assertNothingOnScreen()
        var written: [(name: String, url: URL)] = []
        for state in states {
            let url = folder.appendingPathComponent("\(state.name), dark.png")
            try render(state.view, dark: true, scene: scene, canvas: canvas, top: top, to: url)
            written.append((state.name, url))
            assertNothingOnScreen()
        }
        for state in states where state.light {
            let url = folder.appendingPathComponent("\(state.name), light.png")
            try render(state.view, dark: false, scene: scene, canvas: canvas, top: top, to: url)
            written.append(("\(state.name) (light)", url))
        }
        try overview(tool, written, to: folder.appendingPathComponent("Overview.png"))
        assertNothingOnScreen()
    }
}

/// What's behind: a real macOS wallpaper and, optionally, an app window with a document (drawn in SwiftUI,
/// like a TextEdit window).
private struct Backdrop: View {
    let wallpaper: NSImage
    let dark: Bool
    let appWindow: Bool
    let size: CGSize

    var body: some View {
        ZStack {
            Image(nsImage: wallpaper)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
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

/// The README's backdrop: a deep colour field with a few soft glows, drawn here so no wallpaper is needed.
private struct Studio: View {
    let dark: Bool
    let size: CGSize

    var body: some View {
        let w = size.width, h = size.height, r = max(w, h)
        ZStack {
            LinearGradient(colors: dark ? [Color(red: 0.07, green: 0.06, blue: 0.16), Color(red: 0.03, green: 0.05, blue: 0.10)]
                                        : [Color(red: 0.93, green: 0.92, blue: 0.99), Color(red: 0.97, green: 0.93, blue: 0.95)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            glow(dark ? Color(red: 0.42, green: 0.25, blue: 0.95) : Color(red: 0.62, green: 0.55, blue: 1.0), r * 0.75)
                .offset(x: -w * 0.32, y: -h * 0.30)
            glow(dark ? Color(red: 0.05, green: 0.55, blue: 0.85) : Color(red: 0.45, green: 0.78, blue: 1.0), r * 0.70)
                .offset(x: w * 0.38, y: h * 0.28)
            glow(dark ? Color(red: 0.90, green: 0.25, blue: 0.55) : Color(red: 1.0, green: 0.62, blue: 0.75), r * 0.45)
                .offset(x: w * 0.30, y: -h * 0.38)
        }
        .frame(width: w, height: h)
        .clipped()
    }

    private func glow(_ color: Color, _ diameter: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(dark ? 0.55 : 0.6), color.opacity(0)], center: .center,
                                 startRadius: 0, endRadius: diameter / 2))
            .frame(width: diameter, height: diameter)
    }
}

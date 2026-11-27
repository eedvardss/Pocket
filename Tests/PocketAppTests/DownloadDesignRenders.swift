import AppKit
import SwiftUI
import XCTest
@testable import Pocket

/// Renders the four Spotlight-style Download designs in their key states, on screen so the real Liquid
/// Glass samples a backdrop, and captures each with `screencapture -l`. Then lays them out side by side.
/// Runs only with POCKET_DESIGN_OUT set to the folder for the PNGs. Synthetic states only.
@MainActor
final class DownloadDesignRenders: XCTestCase {
    static let link = DownloadDesignLink(url: "https://www.youtube.com/watch?v=Bunny42GardenX", source: .youtube,
                                         title: "Baby bunnies exploring the garden", duration: "4:12", channel: "Garden Channel")
    static let clipboard = "https://youtu.be/Bunny42GardenX"

    static let states: [(String, DownloadDesignState)] = [
        ("empty", .empty(clipboardLink: clipboard)),
        ("pasted", .pasted(link)),
        ("downloading", .downloading(link, progress: 0.38)),
        ("done", .done(link, fileName: "Baby bunnies exploring the garden.mp4")),
    ]

    static let variants: [(String, String, (DownloadDesignState) -> AnyView)] = [
        ("A", "Pure Spotlight bar", { AnyView(DownloadDesignA(state: $0)) }),
        ("B", "Bar + live preview card", { AnyView(DownloadDesignB(state: $0)) }),
        ("C", "Minimal inline capsule", { AnyView(DownloadDesignC(state: $0)) }),
        ("D", "Bar + recent downloads", { AnyView(DownloadDesignD(state: $0)) }),
    ]

    static let canvas = CGSize(width: 760, height: 540)

    func testRenderDesigns() async throws {
        guard let out = ProcessInfo.processInfo.environment["POCKET_DESIGN_OUT"] else { throw XCTSkip("set POCKET_DESIGN_OUT") }
        let folder = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var shots: [String: URL] = [:]
        for (letter, _, make) in Self.variants {
            for (name, state) in Self.states {
                shots["\(letter)-\(name)-dark"] = try await capture(make(state), dark: true, to: folder.appendingPathComponent("\(letter)-\(name)-dark.png"))
            }
            shots["\(letter)-pasted-light"] = try await capture(make(Self.states[1].1), dark: false,
                                                               to: folder.appendingPathComponent("\(letter)-pasted-light.png"))
        }
        try overview(shots, to: folder.appendingPathComponent("Overview.png"))
    }

    // MARK: Capturing

    private func capture(_ design: AnyView, dark: Bool, to url: URL) async throws -> URL {
        let root = ZStack(alignment: .top) {
            Backdrop(dark: dark)
            design.padding(.top, 40)
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height)
        .environment(\.colorScheme, dark ? .dark : .light)

        let screen = NSScreen.main!.visibleFrame
        let window = NSWindow(contentRect: NSRect(x: screen.minX + 40, y: screen.minY + 40, width: Self.canvas.width, height: Self.canvas.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: root)
        window.level = .floating
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(900))

        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try capture.run()
        capture.waitUntilExit()
        XCTAssertEqual(capture.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "screencapture needs Screen Recording permission")
        return url
    }

    // MARK: The overview

    private func overview(_ shots: [String: URL], to url: URL) throws {
        let scale: CGFloat = 0.5
        let cell = CGSize(width: Self.canvas.width * scale, height: Self.canvas.height * scale)
        let gutter: CGFloat = 24, header: CGFloat = 84, rowLabel: CGFloat = 120, title: CGFloat = 70
        let rows = Self.states.map { ($0.0, "\($0.0)-dark") } + [("pasted, light", "pasted-light")]
        let size = CGSize(width: rowLabel + CGFloat(Self.variants.count) * (cell.width + gutter) + gutter,
                          height: title + header + CGFloat(rows.count) * (cell.height + gutter) + gutter)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.09, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        func text(_ string: String, at point: NSPoint, size fontSize: CGFloat, weight: NSFont.Weight, color: NSColor = .white) {
            (string as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: color])
        }
        text("Pocket Download — four Spotlight-style designs", at: NSPoint(x: gutter, y: size.height - 50), size: 28, weight: .bold)
        for (column, variant) in Self.variants.enumerated() {
            let x = rowLabel + gutter + CGFloat(column) * (cell.width + gutter)
            text(variant.0, at: NSPoint(x: x, y: size.height - title - 40), size: 26, weight: .bold)
            text(variant.1, at: NSPoint(x: x + 30, y: size.height - title - 36), size: 18, weight: .medium, color: NSColor(white: 0.75, alpha: 1))
        }
        for (row, (label, suffix)) in rows.enumerated() {
            let y = size.height - title - header - CGFloat(row + 1) * (cell.height + gutter) + gutter
            text(label.capitalized, at: NSPoint(x: gutter, y: y + cell.height / 2 - 10), size: 17, weight: .semibold, color: NSColor(white: 0.7, alpha: 1))
            for (column, variant) in Self.variants.enumerated() {
                guard let shot = shots["\(variant.0)-\(suffix)"], let image = NSImage(contentsOf: shot) else { continue }
                let x = rowLabel + gutter + CGFloat(column) * (cell.width + gutter)
                let rect = NSRect(x: x, y: y, width: cell.width, height: cell.height)
                NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).addClip()
                image.draw(in: rect)
                NSGraphicsContext.current?.restoreGraphicsState()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

/// A stand-in for whatever is behind Spotlight: a wallpaper with soft colour and lines of text, so the
/// glass has something to blur.
private struct Backdrop: View {
    var dark: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: dark ? [Color(red: 0.07, green: 0.08, blue: 0.12), Color(red: 0.12, green: 0.1, blue: 0.16)]
                                        : [Color(red: 0.86, green: 0.9, blue: 0.97), Color(red: 0.96, green: 0.92, blue: 0.9)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(hue: 0.6, saturation: 0.7, brightness: dark ? 0.55 : 0.95).opacity(0.55)).frame(width: 340).blur(radius: 60).offset(x: -220, y: -80)
            Circle().fill(Color(hue: 0.05, saturation: 0.7, brightness: dark ? 0.6 : 1).opacity(0.45)).frame(width: 300).blur(radius: 60).offset(x: 240, y: 140)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(0..<16, id: \.self) { line in
                    RoundedRectangle(cornerRadius: 3)
                        .fill((dark ? Color.white : Color.black).opacity(0.18))
                        .frame(width: CGFloat([620, 540, 660, 480, 600, 520, 640, 560][line % 8]), height: 9)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 30)
            .padding(.leading, 40)
        }
    }
}

import AppKit
import PocketCore
import SwiftUI
import XCTest
@testable import Pocket

/// The README's pictures that no design render already makes: the whole menu, Time Zones somewhere neutral, and
/// the big windows (Photo Editor, PDF, Sketch), captured separately into POCKET_README_CAPTURES and placed on the
/// same backdrop as the rest. Runs only with POCKET_README_OUT set; synthetic content only.
@MainActor
final class ReadmeShots: XCTestCase {
    private var out: String? { ProcessInfo.processInfo.environment["POCKET_README_OUT"] }

    /// The menu as it is in the app, every tool and switch.
    static func menu() -> LauncherModel {
        let model = LauncherModel()
        let tools: [(String, String)] = [
            ("arrow.down.circle", "Download"), ("eye.slash", "Blackout"), ("arrow.triangle.2.circlepath", "Convert"),
            ("arrow.down.right.and.arrow.up.left", "Compress"), ("pencil.and.scribble", "Sketch"), ("music.note", "Lyrics"),
            ("gauge.with.dots.needle.67percent", "Speed Test"), ("stethoscope", "Mac Check"), ("camera.viewfinder", "Screenshots"),
            ("camera.filters", "Photo Editor"), ("sparkles.rectangle.stack", "Beautify"), ("doc.richtext", "PDF"), ("person.and.background.dotted", "Remove Background"),
            ("eyedropper", "Color Picker"), ("globe", "Time Zones"),
        ]
        model.tools = tools.map { LauncherModel.Item(symbol: $0.0, title: $0.1) {} }
        model.switches = [
            LauncherModel.Item(symbol: "keyboard", title: "Lock Keyboard") {},
            LauncherModel.Item(symbol: "textformat", title: "Clean Copied Text", isToggle: true) {},
            LauncherModel.Item(symbol: "link", title: "Clean Copied Links", isToggle: true) {},
            LauncherModel.Item(symbol: "power", title: "Quit Pocket", hint: "⌘Q") {},
        ]
        model.cleanTextOn = true
        model.cleanLinksOn = true
        return model
    }

    func testMenu() throws {
        guard out != nil else { return }
        try SpotlightRendering.readme("menu", LauncherView(model: Self.menu()))
        let searching = Self.menu()
        searching.query = "pic"
        try SpotlightRendering.readme("menu-search", LauncherView(model: searching))
    }

    func testTimeZones() throws {
        guard out != nil else { return }
        // Run with TZ set (TZ=America/Los_Angeles) so "here" is somewhere neutral rather than wherever this Mac is.
        let model = TimeZoneModel(defaults: UserDefaults(suiteName: "pocket-readme-\(UUID().uuidString)")!)
        model.text = "3pm tokyo"
        try SpotlightRendering.readme("time-zones", TimeZoneView(model: model))
    }

    /// The overlay hanging from the top of the screen, mid-song, with made-up lyrics and artwork.
    func testLyrics() throws {
        guard out != nil else { return }
        let state = LyricsState()
        state.mode = .expanded
        state.title = "Midnight Drive"
        state.artist = "The Placeholders"
        state.hasTrack = true
        state.playing = true
        state.lines = ["Engines hum beneath the stars", "Streetlights hum a quiet tune", "We chase the edges of the moon",
                       "Windows down, the city glows", "Where it ends, nobody knows", "Hold on tight, we're nearly home"]
            .enumerated().map { LyricLine(time: Double($0.offset) * 4, text: $0.element) }
        state.currentIndex = 2
        let art = ImageRenderer(content: ZStack {
            LinearGradient(colors: [Color(red: 0.95, green: 0.35, blue: 0.5), Color(red: 0.45, green: 0.25, blue: 0.95)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.white.opacity(0.85)).frame(width: 46, height: 46)
        }.frame(width: 160, height: 160))
        art.scale = 2
        state.artwork = art.nsImage
        let size = LyricsState.Mode.expanded.size
        let screenTop = VStack(spacing: 0) {
            // The top of the screen, which the overlay hangs from.
            Rectangle().fill(.black).frame(height: 30)
            LyricsIslandView(state: state, control: { _ in }, resize: {}, close: {})
                .frame(width: size.width, height: size.height)
                .padding(.bottom, 44)
        }
        .frame(width: size.width + 260)
        try SpotlightRendering.readme("lyrics", screenTop, margin: 0)
    }

    /// Each captured window (a PNG at 2x, from `screencapture -o -l`) on the backdrop, with a window's shadow.
    func testWindows() throws {
        guard out != nil, let captures = ProcessInfo.processInfo.environment["POCKET_README_CAPTURES"] else { return }
        for name in ["photo-editor", "pdf", "sketch"] {
            let url = URL(fileURLWithPath: captures).appendingPathComponent("\(name).png")
            guard let rep = NSBitmapImageRep(data: (try? Data(contentsOf: url)) ?? Data()), let image = rep.cgImage else { continue }
            let size = CGSize(width: CGFloat(rep.pixelsWide) / 2, height: CGFloat(rep.pixelsHigh) / 2)
            let window = Image(decorative: image, scale: 2)
                .resizable()
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
            try SpotlightRendering.readme(name, window, margin: 56)
        }
    }
}

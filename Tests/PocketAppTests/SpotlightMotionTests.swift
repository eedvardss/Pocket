import AppKit
import SwiftUI
import XCTest
@testable import Pocket
import PocketCore

/// The window never resizes when the content changes (the panel grows and shrinks inside it, animated by
/// SwiftUI), no state is ever drawn as an empty frame, only the glass takes clicks, and the menu hangs right
/// under the menu bar. All without showing a window.
@MainActor
final class SpotlightMotionTests: XCTestCase {
    private func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }

    /// The glass shapes a view draws, laid out offscreen in a window-sized root.
    private func glass<V: View>(_ view: V, size: CGSize = CGSize(width: 780, height: 1000)) -> [CGRect] {
        let frames = SpotlightGlassFrames()
        let hosting = NSHostingView(rootView: SpotlightRoot(content: view, glass: frames))
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        settle()
        return frames.frames
    }

    func testWindowFrameNeverChangesWithTheContent() throws {
        let download = DownloadPanel()
        let window = try XCTUnwrap(download.window)
        let start = window.frame
        let file = URL(fileURLWithPath: "/tmp/Clip [x] [1080p].mp4")
        for (link, phase) in [("", DownloadModel.Phase.editing), (DownloadWindowTests.link, .editing),
                              (DownloadWindowTests.link, .downloading(kind: .video, title: "Clip", fraction: 0.4)), ("", .done(file)),
                              (DownloadWindowTests.link, .failed("No")), ("", .editing)] {
            download.model.preview(link: link, phase: phase, recents: DownloadWindowTests.recents, clipboardHasLink: true)
            settle()
            XCTAssertEqual(window.frame, start, "the window keeps its frame in every state")
        }
        let check = MacCheckPanel()
        let checkStart = try XCTUnwrap(check.window).frame
        check.model.previewSampling(progress: 0.3)
        settle()
        check.model.preview(MacCheckSnapshots.busy, startup: MacCheckSnapshots.startup, space: .done(MacCheckSnapshots.space))
        settle()
        XCTAssertEqual(check.window?.frame, checkStart)
        XCTAssertFalse(window.isVisible)
        SpotlightRendering.assertNothingOnScreen()
    }

    func testNoStateIsDrawnEmptyAndTheBarNeverMoves() {
        let model = DownloadModel()
        let file = URL(fileURLWithPath: "/tmp/Clip [x] [1080p].mp4")
        var barFrames: [CGRect] = []
        let states: [(String, DownloadModel.Phase, Int)] = [
            ("", .editing, 2), (DownloadWindowTests.link, .editing, 2),
            (DownloadWindowTests.link, .downloading(kind: .video, title: "Clip", fraction: 0.4), 1), ("", .done(file), 2),
        ]
        for (link, phase, shapes) in states {
            model.preview(link: link, phase: phase, recents: DownloadWindowTests.recents)
            let frames = glass(DownloadView(model: model))
            XCTAssertEqual(frames.count, shapes, "\(phase): bar\(shapes == 2 ? " and panel" : "")")
            XCTAssertTrue(frames.allSatisfy { $0.width > 100 && $0.height > 40 }, "\(phase): no empty glass")
            barFrames.append(frames.min { $0.minY < $1.minY } ?? .zero)
        }
        XCTAssertEqual(Set(barFrames.map(\.minY)).count, 1, "the bar stays put while the panel changes below it")
        XCTAssertTrue(barFrames.allSatisfy { $0.height == Spot.barHeight && $0.width == Spot.width })

        // The same for the other tools' first and last states.
        let check = MacCheckModel()
        check.previewSampling(progress: 0.5)
        let sampling = glass(MacCheckView(model: check))
        check.preview(MacCheckSnapshots.busy, startup: MacCheckSnapshots.startup)
        let done = glass(MacCheckView(model: check))
        XCTAssertEqual(sampling.count, 1)
        XCTAssertEqual(done.count, 2)
        XCTAssertEqual(sampling.first?.minY, done.min { $0.minY < $1.minY }?.minY)
    }

    func testOnlyTheGlassTakesClicks() throws {
        let panel = DownloadPanel()
        panel.model.preview(link: DownloadWindowTests.link)
        let window = try XCTUnwrap(panel.window)
        window.setFrame(NSRect(x: 100, y: 100, width: window.frame.width, height: 900), display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        settle()
        XCTAssertEqual(panel.glass.frames.count, 2)
        let bar = try XCTUnwrap(panel.glass.frames.min { $0.minY < $1.minY })
        // From the content's top-left space to the screen.
        func screen(_ point: CGPoint) -> NSPoint { NSPoint(x: window.frame.minX + point.x, y: window.frame.maxY - point.y) }
        XCTAssertTrue(panel.isOnGlass(screen(CGPoint(x: bar.midX, y: bar.midY))))
        XCTAssertFalse(panel.isOnGlass(screen(CGPoint(x: bar.midX, y: 880))), "the clear part below the panel lets clicks through")
        XCTAssertFalse(panel.isOnGlass(screen(CGPoint(x: 10, y: bar.midY))), "and so does the shadow's margin")
        XCTAssertFalse(window.isVisible)
    }

    func testOneSpotlightWindowAtATime() {
        let a = DownloadPanel(), b = SpeedTestPanel()
        let lock = SpotlightPanel(Text("Keyboard locked"), closesWhenInactive: false)
        lock.isExclusive = false
        SpotlightPanel.opening(lock)
        SpotlightPanel.opening(a)
        XCTAssertTrue(a.isOpen)
        SpotlightPanel.opening(b)
        XCTAssertFalse(a.isOpen, "opening B closes A")
        XCTAssertTrue(b.isOpen)
        XCTAssertTrue(lock.isOpen, "the keyboard lock's bar stays up")
        XCTAssertEqual(Set(SpotlightPanel.openPanels.map(ObjectIdentifier.init)), [ObjectIdentifier(b), ObjectIdentifier(lock)])
        b.close()
        lock.close()
        XCTAssertTrue(SpotlightPanel.openPanels.isEmpty)
        XCTAssertFalse(a.window!.isVisible || b.window!.isVisible, "nothing was shown")
    }

    func testLosingFocusCloses() {
        let own = SpotlightWindow(size: NSSize(width: 10, height: 10))
        let other = SpotlightWindow(size: NSSize(width: 10, height: 10))
        let dialog = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        XCTAssertTrue(SpotlightPanel.closesOnResign(appActive: false, newKey: nil, own: own), "another app was clicked")
        XCTAssertTrue(SpotlightPanel.closesOnResign(appActive: true, newKey: nil, own: own), "nothing of Pocket's took focus")
        XCTAssertTrue(SpotlightPanel.closesOnResign(appActive: true, newKey: other, own: own), "another Spotlight window")
        XCTAssertFalse(SpotlightPanel.closesOnResign(appActive: true, newKey: dialog, own: own), "Pocket's own dialog or Quick Look")
        XCTAssertFalse(SpotlightPanel.closesOnResign(appActive: true, newKey: own, own: own))
        let editor = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        XCTAssertTrue(SpotlightPanel.closesOnResign(appActive: true, newKey: editor, own: own),
                      "one of Pocket's windows (Photo Editor) came forward: don't float over it")
    }

    func testSpeedTestIsOnlyTheBar() {
        let model = SpeedTestModel(toolAvailable: true, history: [])
        for state in 0..<3 {
            if state == 1 { model.preview(progress: SpeedTest.Progress(downloadMbps: 96, uploadMbps: 31, responsivenessRPM: 500)) }
            if state == 2 { model.preview(result: SpotlightToolTests.speed) }
            let frames = glass(SpeedTestView(model: model))
            XCTAssertEqual(frames.count, 1, "no panel, in any state")
            XCTAssertEqual(frames.first?.width, Spot.width)
        }
    }

    func testMenuHangsJustBelowTheMenuBar() {
        let natural = NSSize(width: 230 + Spot.shadowInsets.leading + Spot.shadowInsets.trailing,
                             height: 300 + Spot.shadowInsets.top + Spot.shadowInsets.bottom)
        // A MacBook with a notch (taller menu bar) and an external display.
        for (screen, menuBar) in [(NSRect(x: 0, y: 0, width: 1512, height: 982), 37.0), (NSRect(x: 0, y: 0, width: 1920, height: 1080), 24.0)] {
            let bottom = screen.maxY - menuBar
            let icon = NSRect(x: 1100, y: bottom, width: 34, height: menuBar)
            let frame = LauncherPanel.frame(icon: icon, menuBarBottom: bottom, natural: natural, screen: screen)
            let glassTop = frame.maxY - Spot.shadowInsets.top
            XCTAssertEqual(glassTop, bottom - LauncherPanel.gapBelowMenuBar, "\(menuBar)pt menu bar")
            XCTAssertEqual(frame.minX + Spot.shadowInsets.leading, icon.minX, "lined up under the icon")
            // Near the right edge it moves left to stay on screen.
            let edge = LauncherPanel.frame(icon: NSRect(x: screen.maxX - 40, y: bottom, width: 34, height: menuBar), menuBarBottom: bottom,
                                           natural: natural, screen: screen)
            XCTAssertLessThanOrEqual(edge.maxX - Spot.shadowInsets.trailing, screen.maxX - 6)
        }
    }

    func testSpotlightWindowMayReachUnderTheMenuBar() {
        let window = SpotlightWindow(size: NSSize(width: 300, height: 300))
        let high = NSRect(x: 0, y: 5000, width: 300, height: 300)
        XCTAssertEqual(window.constrainFrameRect(high, to: NSScreen.main), high, "AppKit mustn't push the menu down")
    }
}

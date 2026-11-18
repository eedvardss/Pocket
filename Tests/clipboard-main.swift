import Cocoa
class Capture:BlackoutPanel {
    var captured:URL?;var owned:URL?
    override func load(_ file:URL,ownedDirectory:URL?=nil){captured=file;owned=ownedDirectory}
    func clear(){if let owned=owned{try? FileManager.default.removeItem(at:owned)};captured=nil;owned=nil}
}
let app=NSApplication.shared;app.setActivationPolicy(.prohibited)
let board=NSPasteboard(name:NSPasteboard.Name("PocketTest-"+UUID().uuidString))
let panel=Capture()
let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:8,pixelsHigh:8,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
let png=bitmap.representation(using:.png,properties:[:])!
board.clearContents();board.setData(png,forType:.png);panel.paste(from:board)
assert(panel.captured?.pathExtension=="png");assert(try! Data(contentsOf:panel.captured!)==png);panel.clear()
let pdf=Data("%PDF-1.7 test bytes".utf8)
board.clearContents();board.setData(pdf,forType:.pdf);panel.paste(from:board)
assert(panel.captured?.pathExtension=="pdf");assert(try! Data(contentsOf:panel.captured!)==pdf);panel.clear()
let file=URL(fileURLWithPath:"/Users/edvards/Documents/Codex/2026-09-15/do-a/work/blackout-fixture.pdf")
board.clearContents();board.writeObjects([file as NSURL]);panel.paste(from:board)
assert(panel.captured==file);assert(panel.owned==nil)

print("PASS: PNG pixels, PDF data, and copied file URLs import through an isolated pasteboard; system clipboard untouched")

// Exercise the SwiftUI host keyboard path as well as direct imports.
board.clearContents();board.writeObjects([file as NSURL]);panel.clear()
panel.host.onPaste={panel.paste(from:board)}
let pasteKey=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,windowNumber:panel.window!.windowNumber,context:nil,characters:"v",charactersIgnoringModifiers:"v",isARepeat:false,keyCode:9)!
assert(panel.host.performKeyEquivalent(with:pasteKey))
assert(panel.captured==file)
panel.clear()
let plainKey=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:panel.window!.windowNumber,context:nil,characters:"v",charactersIgnoringModifiers:"v",isARepeat:false,keyCode:9)!
_ = panel.host.performKeyEquivalent(with:plainKey)
assert(panel.captured==nil)
print("PASS: Command-V imports copied Finder files through the SwiftUI host; plain V does not")
board.releaseGlobally()

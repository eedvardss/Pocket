import Cocoa
import SwiftUI
import UniformTypeIdentifiers

class BlackoutCanvas:NSView {
    var image:NSImage?;var boxes=[NSRect]();var changed:(([NSRect])->Void)?;var origin:NSPoint?
    override var isFlipped:Bool{true}
    var imageRect:NSRect {guard let image=image else{return .zero};let s=min(bounds.width/image.size.width,bounds.height/image.size.height);let size=NSSize(width:image.size.width*s,height:image.size.height*s);return NSRect(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2,width:size.width,height:size.height)}
    override func draw(_ dirtyRect:NSRect){image?.draw(in:imageRect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil);NSColor.black.setFill();for b in boxes{NSRect(x:imageRect.minX+b.minX*imageRect.width,y:imageRect.minY+b.minY*imageRect.height,width:b.width*imageRect.width,height:b.height*imageRect.height).fill()}}
    func point(_ event:NSEvent)->NSPoint{let p=convert(event.locationInWindow,from:nil),r=imageRect;return NSPoint(x:min(1,max(0,(p.x-r.minX)/r.width)),y:min(1,max(0,(p.y-r.minY)/r.height)))}
    override func mouseDown(with event:NSEvent){guard image != nil,imageRect.contains(convert(event.locationInWindow,from:nil)) else{return};origin=point(event);boxes.append(.zero)}
    override func mouseDragged(with event:NSEvent){guard let a=origin else{return};let b=point(event);boxes[boxes.count-1]=NSRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y));needsDisplay=true}
    override func mouseUp(with event:NSEvent){guard origin != nil else{return};mouseDragged(with:event);origin=nil;boxes.removeAll{$0.width<0.001 || $0.height<0.001};changed?(boxes)}
}
final class BlackoutState:ObservableObject {
    @Published var image:NSImage?
    @Published var boxes=[NSRect]()
    @Published var page=0
    @Published var count=0
    @Published var busy=false
    @Published var hasEdits=false
}
struct RedactionSurface:NSViewRepresentable {
    @ObservedObject var state:BlackoutState
    let changed:([NSRect])->Void
    func makeNSView(context:Context)->BlackoutCanvas{let view=BlackoutCanvas();view.setAccessibilityLabel("Document. Draw rectangles to redact.");return view}
    func updateNSView(_ view:BlackoutCanvas,context:Context){view.image=state.image;view.boxes=state.boxes;view.changed=changed;view.needsDisplay=true}
}
struct BlackoutView:View {
    @ObservedObject var state:BlackoutState
    let open:()->Void,previous:()->Void,next:()->Void,undo:()->Void,save:()->Void,changed:([NSRect])->Void
    var body:some View {
        Group {
            if state.image == nil {
                ZStack {
                    Color.clear
                    if state.busy {ProgressView().controlSize(.small)}
                    else {Button("Open",action:open).buttonStyle(.glass).controlSize(.large)}
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                VStack(spacing:0){
                    HStack(spacing:8){
                        Button("Open",action:open)
                        if state.count>1 {
                            Button(action:previous){Image(systemName:"chevron.left")}.disabled(state.page==0).help("Previous page")
                            Text("\(state.page+1) / \(state.count)").font(.system(size:12)).monospacedDigit().foregroundStyle(.secondary)
                            Button(action:next){Image(systemName:"chevron.right")}.disabled(state.page+1==state.count).help("Next page")
                        }
                        Spacer(minLength:8)
                        if state.busy {ProgressView().controlSize(.small)}
                        Button(action:undo){Image(systemName:"arrow.uturn.backward")}.disabled(state.boxes.isEmpty).help("Undo")
                        Button("Save",action:save).disabled(!state.hasEdits)
                    }.buttonStyle(.glass).controlSize(.regular).padding(.horizontal,10).frame(height:44).disabled(state.busy)
                    RedactionSurface(state:state,changed:changed).allowsHitTesting(!state.busy).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
        }
    }
}
final class PasteHost:NSHostingView<BlackoutView> {
    var onPaste:(()->Void)?
    override var acceptsFirstResponder:Bool{true}
    @objc func paste(_ sender:Any?){onPaste?()}
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        let modifiers=event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock,.numericPad,.function])
        if event.type == .keyDown,modifiers == .command,event.charactersIgnoringModifiers?.lowercased() == "v",window?.attachedSheet == nil {
            onPaste?();return true
        }
        return super.performKeyEquivalent(with:event)
    }
}
class BlackoutPanel:Panel {
    let state=BlackoutState()
    var pages=[String]();var rectangles=[Int:[NSRect]]();var source:URL?;var temporary:URL?;var pastedSource:URL?
    var host:PasteHost!
    init(){
        super.init("Blackout",280,150)
        let view=BlackoutView(state:state,open:{},previous:{},next:{},undo:{},save:{},changed:{_ in})
        host=PasteHost(rootView:view);host.sizingOptions=[]
        host.rootView=BlackoutView(state:state,open:{[weak self] in self?.open()},previous:{[weak self] in self?.navigate(-1)},next:{[weak self] in self?.navigate(1)},undo:{[weak self] in self?.undo()},save:{[weak self] in self?.export()},changed:{[weak self] b in guard let self=self else{return};self.rectangles[self.state.page]=b;self.state.boxes=b;self.state.hasEdits=self.rectangles.values.contains{!$0.isEmpty}})
        host.onPaste={[weak self] in self?.paste()}
        window!.contentView=host;window!.contentMinSize=NSSize(width:280,height:120);window!.initialFirstResponder=host
    }
    required init?(coder:NSCoder){fatalError()}
    override func present(){super.present();window?.makeFirstResponder(host)}
    @objc func open(){
        guard !state.busy else{return}
        let panel=NSOpenPanel();panel.allowedContentTypes=[.image,.pdf];panel.allowsMultipleSelection=false
        if panel.runModal() == .OK,let url=panel.url{load(url)}
    }
    @objc func paste(_ sender:Any?){paste(from:.general)}
    func paste(from board:NSPasteboard = .general){
        guard !state.busy else{return}
        if let urls=board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],let url=urls.first {load(url);return}
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("pocket-paste-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            var file:URL
            if let data=board.data(forType:.pdf){file=directory.appendingPathComponent("Pasted.pdf");try data.write(to:file)}
            else if let data=board.data(forType:.png){file=directory.appendingPathComponent("Pasted.png");try data.write(to:file)}
            else if let image=NSImage(pasteboard:board),let tiff=image.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let data=bitmap.representation(using:.png,properties:[:]){file=directory.appendingPathComponent("Pasted.png");try data.write(to:file)}
            else {
                try? FileManager.default.removeItem(at:directory)
                let value=board.string(forType:.URL) ?? board.string(forType:.string) ?? ""
                if let url=URL(string:value.trimmingCharacters(in:.whitespacesAndNewlines)),["https","http"].contains(url.scheme?.lowercased() ?? "") {pasteImageLink(url);return}
                throw NSError(domain:"Pocket",code:1,userInfo:[NSLocalizedDescriptionKey:"Copy an image, PDF, or file, then paste it here."])
            }
            load(file,ownedDirectory:directory)
        }catch{try? FileManager.default.removeItem(at:directory);showError(error)}
    }
    func pasteImageLink(_ url:URL){
        state.busy=true
        var request=URLRequest(url:url);request.timeoutInterval=30
        URLSession.shared.dataTask(with:request){[weak self] data,response,error in
            DispatchQueue.main.async {
                guard let self=self else{return};self.state.busy=false
                let directory=FileManager.default.temporaryDirectory.appendingPathComponent("pocket-paste-\(UUID().uuidString)")
                do {
                    if let error=error{throw error}
                    guard let response=response as? HTTPURLResponse,(200..<300).contains(response.statusCode),let data=data else{throw NSError(domain:"Pocket",code:1,userInfo:[NSLocalizedDescriptionKey:"Couldn’t open the copied image link."])}
                    let bytes:Data;let ext:String
                    if data.starts(with:Data("%PDF-".utf8)){bytes=data;ext="pdf"}
                    else if let image=NSImage(data:data),let tiff=image.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let png=bitmap.representation(using:.png,properties:[:]){bytes=png;ext="png"}
                    else{throw NSError(domain:"Pocket",code:1,userInfo:[NSLocalizedDescriptionKey:"That link points to a web page. Copy the image itself or its direct image address."])}
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    let file=directory.appendingPathComponent("Pasted."+ext);try bytes.write(to:file)
                    self.load(file,ownedDirectory:directory)
                }catch{try? FileManager.default.removeItem(at:directory);showError(error)}
            }
        }.resume()
    }
    func load(_ file:URL,ownedDirectory:URL?=nil){
        guard !state.busy else{return};state.busy=true
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("pocket-preview-\(UUID().uuidString)")
        worker("prepare",["src":file.path,"dest":temp.path]){[weak self] r in
            guard let self=self else{try? FileManager.default.removeItem(at:temp);return};self.state.busy=false
            switch r {
            case .success(let d):
                guard let paths=d["pages"] as? [String],!paths.isEmpty else{try? FileManager.default.removeItem(at:temp);return}
                if let old=self.temporary{try? FileManager.default.removeItem(at:old)}
                if let old=self.pastedSource{try? FileManager.default.removeItem(at:old)}
                self.temporary=temp;self.pastedSource=ownedDirectory;self.source=file;self.pages=paths;self.rectangles=[:];self.state.page=0;self.state.count=paths.count;self.state.hasEdits=false;self.display();self.window?.makeFirstResponder(self.host)
            case .failure(let e):try? FileManager.default.removeItem(at:temp);if let ownedDirectory=ownedDirectory{try? FileManager.default.removeItem(at:ownedDirectory)};showError(e)
            }
        }
    }
    func display(){
        guard pages.indices.contains(state.page),let image=NSImage(contentsOfFile:pages[state.page]) else{return}
        state.image=image;state.boxes=rectangles[state.page] ?? []
        let visible=(window?.screen ?? NSScreen.main)!.visibleFrame
        let scale=min(1,min(visible.width*0.8/image.size.width,(visible.height*0.8-70)/image.size.height))
        let size=NSSize(width:max(360,image.size.width*scale),height:image.size.height*scale+44)
        window?.setContentSize(size);window?.center()
    }
    func navigate(_ direction:Int){let page=state.page+direction;guard !state.busy,pages.indices.contains(page) else{return};state.page=page;display()}
    @objc func undo(){guard !state.busy,!(rectangles[state.page] ?? []).isEmpty else{return};rectangles[state.page]?.removeLast();state.boxes=rectangles[state.page] ?? [];state.hasEdits=rectangles.values.contains{!$0.isEmpty}}
    @objc func export(){
        guard !state.busy,let source=source else{return};let panel=NSSavePanel();let ext=source.pathExtension.lowercased()=="pdf" ? "pdf":"png"
        panel.nameFieldStringValue=source.deletingPathExtension().lastPathComponent+"-redacted."+ext;panel.allowedContentTypes=ext=="pdf" ? [.pdf]:[.png]
        guard panel.runModal() == .OK,let dest=panel.url else{return}
        var boxes=[String:[[Double]]]();for (i,rs) in rectangles{boxes[String(i)]=rs.map{[Double($0.minX),Double($0.minY),Double($0.width),Double($0.height)]}}
        state.busy=true
        worker("redact",["src":source.path,"dest":dest.path,"boxes":boxes]){[weak self] r in self?.state.busy=false;switch r{case .success:NSWorkspace.shared.activateFileViewerSelecting([dest]);case .failure(let e):showError(e)}}
    }
    deinit{for url in [temporary,pastedSource].compactMap({$0}){try? FileManager.default.removeItem(at:url)}}
}

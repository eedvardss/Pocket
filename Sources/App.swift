import Cocoa
import WebKit
import UniformTypeIdentifiers

let resource = Bundle.main.resourceURL!
let python = "/opt/homebrew/bin/python3"
func worker(_ action:String,_ input:[String:Any],_ done:@escaping(Result<[String:Any],Error>)->Void) {
    DispatchQueue.global(qos:.userInitiated).async {
        do {
            let p=Process();p.executableURL=URL(fileURLWithPath:python)
            p.arguments=[resource.appendingPathComponent("worker.py").path,action]
            var env=ProcessInfo.processInfo.environment;env["PYTHONPATH"]=resource.appendingPathComponent("python").path;p.environment=env
            let stdin=Pipe(),stdout=Pipe(),stderr=Pipe();p.standardInput=stdin;p.standardOutput=stdout;p.standardError=stderr
            try p.run();stdin.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject:input));try? stdin.fileHandleForWriting.close()
            let data=stdout.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
            let result=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] ?? [:]
            if let err=result["error"] as? String {throw NSError(domain:"Pocket",code:1,userInfo:[NSLocalizedDescriptionKey:err])}
            if p.terminationStatus != 0 {throw NSError(domain:"Pocket",code:2,userInfo:[NSLocalizedDescriptionKey:String(data:stderr.fileHandleForReading.readDataToEndOfFile(),encoding:.utf8) ?? "Could not finish."])}
            DispatchQueue.main.async {done(.success(result))}
        } catch {DispatchQueue.main.async {done(.failure(error))}}
    }
}
func button(_ title:String,_ target:AnyObject,_ action:Selector)->NSButton {let b=NSButton(title:title,target:target,action:action);b.bezelStyle = .glass;return b}
func label(_ text:String)->NSTextField {NSTextField(labelWithString:text)}
func showError(_ error:Error) {let a=NSAlert();a.messageText="Couldn’t finish";a.informativeText=error.localizedDescription;a.runModal()}
func pickFile()->URL? {let p=NSOpenPanel();p.canChooseDirectories=false;p.allowsMultipleSelection=false;return p.runModal() == .OK ? p.url:nil}
func pickFolder()->URL? {let p=NSOpenPanel();p.canChooseDirectories=true;p.canChooseFiles=false;p.canCreateDirectories=true;return p.runModal() == .OK ? p.url:nil}

class Panel:NSWindowController {
    let stack=NSStackView();let status=label("")
    init(_ title:String,_ width:CGFloat=430,_ height:CGFloat=185) {
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:width,height:height),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        w.title=title;w.isReleasedWhenClosed=false;w.titlebarAppearsTransparent=true;w.hidesOnDeactivate=true
        let glass=NSGlassEffectView(frame:w.contentView!.bounds);glass.style = .regular;glass.cornerRadius=16
        let body=NSView(frame:glass.bounds);body.autoresizingMask=[.width,.height];glass.contentView=body;w.contentView=glass
        super.init(window:w)
        stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=16;stack.translatesAutoresizingMaskIntoConstraints=false
        (w.contentView as! NSGlassEffectView).contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:w.contentView!.leadingAnchor,constant:22),stack.trailingAnchor.constraint(equalTo:w.contentView!.trailingAnchor,constant:-22),stack.topAnchor.constraint(equalTo:w.contentView!.topAnchor,constant:22)])
        status.textColor = .secondaryLabelColor;status.font = .systemFont(ofSize:12);status.lineBreakMode = .byWordWrapping;status.maximumNumberOfLines=6
        w.center()
    }
    required init?(coder:NSCoder){fatalError()}
    func present(){showWindow(nil);NSApp.activate(ignoringOtherApps:true);window?.makeKeyAndOrderFront(nil)}
    func row(_ views:[NSView]) {let r=NSStackView(views:views);r.spacing=10;stack.addArrangedSubview(r)}
    func result(_ value:Result<[String:Any],Error>) {
        switch value {case .success(let d):status.stringValue=d["message"] as? String ?? "Saved";if let path=d["path"] as? String{NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])}
        case .failure(let e):status.stringValue=e.localizedDescription}
    }
}
class DownloadPanel:Panel, NSTextFieldDelegate {
    let link=NSTextField();var go:NSButton!;var more:NSButton!;var quality="Best"
    var destination=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    init(){
        super.init("Download",460,90)
        if let saved=UserDefaults.standard.string(forKey:"downloadFolder"){destination=URL(fileURLWithPath:saved)}
        quality=UserDefaults.standard.string(forKey:"downloadQuality") ?? "Best"
        let w=window!;w.styleMask.remove(.resizable);w.styleMask.insert(.fullSizeContentView);w.isOpaque=false;w.backgroundColor = .clear
        let glass=w.contentView as! NSGlassEffectView;glass.cornerRadius=20
        stack.removeFromSuperview()
        let content=glass.contentView!
        link.placeholderString="Paste link";link.delegate=self;link.font = .systemFont(ofSize:14);link.bezelStyle = .roundedBezel;link.usesSingleLineMode=true;link.maximumNumberOfLines=1;link.lineBreakMode = .byTruncatingTail;link.cell?.wraps=false;link.cell?.isScrollable=true
        go=button("Save",self,#selector(start));go.keyEquivalent="\r";go.isEnabled=false;go.controlSize = .regular
        more=NSButton(image:NSImage(systemSymbolName:"ellipsis",accessibilityDescription:"Options")!,target:self,action:#selector(options(_:)));more.bezelStyle = .glass;more.toolTip="Options"
        let controls=NSStackView(views:[link,go,more]);controls.spacing=10;controls.translatesAutoresizingMaskIntoConstraints=false;content.addSubview(controls)
        status.translatesAutoresizingMaskIntoConstraints=false;status.maximumNumberOfLines=1;content.addSubview(status)
        NSLayoutConstraint.activate([controls.topAnchor.constraint(equalTo:content.topAnchor,constant:36),controls.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:14),controls.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-14),link.heightAnchor.constraint(equalToConstant:28),go.widthAnchor.constraint(equalToConstant:64),more.widthAnchor.constraint(equalToConstant:32),status.topAnchor.constraint(equalTo:controls.bottomAnchor,constant:4),status.leadingAnchor.constraint(equalTo:controls.leadingAnchor),status.trailingAnchor.constraint(equalTo:controls.trailingAnchor)])
        w.initialFirstResponder=link
    }
    required init?(coder:NSCoder){fatalError()}
    func controlTextDidChange(_ notification:Notification){go.isEnabled = !link.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty;status.stringValue=""}
    @objc func options(_ sender:NSButton){
        let menu=NSMenu()
        let heading=NSMenuItem(title:"Quality",action:nil,keyEquivalent:"");heading.isEnabled=false;menu.addItem(heading)
        for title in ["Best","2160p","1440p","1080p","720p","480p"]{let item=NSMenuItem(title:title,action:#selector(selectQuality(_:)),keyEquivalent:"");item.target=self;item.state=quality==title ? .on:.off;menu.addItem(item)}
        menu.addItem(.separator())
        let folder=NSMenuItem(title:"Save to folder",action:#selector(folder),keyEquivalent:"");folder.target=self;folder.toolTip=destination.path;menu.addItem(folder)
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.minY-4),in:sender)
    }
    @objc func selectQuality(_ sender:NSMenuItem){quality=sender.title;UserDefaults.standard.set(quality,forKey:"downloadQuality")}
    @objc func folder(){if let p=pickFolder(){destination=p;UserDefaults.standard.set(p.path,forKey:"downloadFolder")}}
    @objc func start(){let url=link.stringValue.trimmingCharacters(in:.whitespacesAndNewlines);guard !url.isEmpty else{return};go.isEnabled=false;link.isEnabled=false;more.isEnabled=false;status.stringValue="Saving…"
        worker("download",["url":url,"directory":destination.path,"kind":"Video","quality":quality]){r in
            self.go.isEnabled=true;self.link.isEnabled=true;self.more.isEnabled=true
            switch r {
            case .success:
                self.link.stringValue="";self.status.stringValue="";self.go.isEnabled=false
                self.window?.close()
            case .failure(let e):self.status.stringValue="Couldn’t save";showError(e)
            }
        }
    }
}
class WebPanel:Panel,WKScriptMessageHandler,WKUIDelegate,WKNavigationDelegate {
    var server:Process?;var web:WKWebView!;var ready=false
    var formatsLoaded:(([String])->Void)?;var completion:((Result<[String:Any],Error>)->Void)?;var destination:URL?
    func convertFile(_ file:URL,directory:URL,ext:String,done:@escaping(Result<[String:Any],Error>)->Void){
        guard ready else{done(.failure(NSError(domain:"Pocket",code:1,userInfo:[NSLocalizedDescriptionKey:"Formats are still loading. Try again in a moment."])));return}
        do{let data=try Data(contentsOf:file);let args=try JSONSerialization.data(withJSONObject:[file.lastPathComponent,data.base64EncodedString(),ext]);let json=String(data:args,encoding:.utf8)!;destination=directory;completion=done;web.evaluateJavaScript("window.pocketConvert(..."+json+")"){_,error in if let error=error{self.completion?(.failure(error));self.completion=nil}}}catch{done(.failure(error))}
    }
    init(){super.init("Convert",660,480);stack.removeFromSuperview()
        let config=WKWebViewConfiguration();config.userContentController.add(self,name:"save")
        web=WKWebView(frame:window!.contentView!.bounds,configuration:config);web.autoresizingMask=[.width,.height];web.uiDelegate=self;web.navigationDelegate=self;(window!.contentView as! NSGlassEffectView).contentView!.addSubview(web)
        let p=Process();p.executableURL=URL(fileURLWithPath:python);p.arguments=[resource.appendingPathComponent("serve.py").path,resource.appendingPathComponent("converter").path];let pipe=Pipe();p.standardOutput=pipe;p.standardError=FileHandle.nullDevice
        do {try p.run();server=p;DispatchQueue.global().async{let data=pipe.fileHandleForReading.availableData;let port=String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "";DispatchQueue.main.async{self.web.load(URLRequest(url:URL(string:"http://127.0.0.1:\(port)/convert/")!))}}}catch{showError(error)}
    }
    required init?(coder:NSCoder){fatalError()}
    func userContentController(_ u:WKUserContentController,didReceive message:WKScriptMessage){
        guard let d=message.body as? [String:Any] else{return}
        if let formats=d["formats"] as? [String]{ready=true;formatsLoaded?(formats);return}
        if let error=d["error"] as? String{completion?(.failure(NSError(domain:"Pocket",code:1,userInfo:[NSLocalizedDescriptionKey:error])));completion=nil;return}
        guard let b64=d["data"] as? String,let data=Data(base64Encoded:b64),let folder=destination else{return}
        let name=URL(fileURLWithPath:d["name"] as? String ?? "converted").lastPathComponent
        var url=folder.appendingPathComponent(name);var i=2
        while FileManager.default.fileExists(atPath:url.path){url=folder.appendingPathComponent("\(i)-"+name);i+=1}
        do{try data.write(to:url,options:.withoutOverwriting);completion?(.success(["path":url.path]));completion=nil}catch{completion?(.failure(error));completion=nil}
    }
    func webView(_ webView:WKWebView,runOpenPanelWith parameters:WKOpenPanelParameters,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping([URL]?)->Void){let p=NSOpenPanel();p.allowsMultipleSelection=parameters.allowsMultipleSelection;completionHandler(p.runModal() == .OK ? p.urls:nil)}
    func webView(_ webView:WKWebView,decidePolicyFor navigationAction:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){decisionHandler(navigationAction.request.url?.host == "127.0.0.1" ? .allow:.cancel)}
    deinit{server?.terminate()}
}

import Cocoa
import WebKit
import SwiftUI

class SketchPanel:Panel,WKScriptMessageHandler,WKNavigationDelegate,WKUIDelegate,WKDownloadDelegate {
    let state=SketchState()
    var web:WKWebView!
    var server:Process?
    let documentURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Pocket/sketch.json")
    init(){
        super.init("Sketch",940,660)
        let config=WKWebViewConfiguration()
        config.userContentController.add(self,name:"sketch")
        if let data=try? Data(contentsOf:documentURL),let json=String(data:data,encoding:.utf8){
            config.userContentController.addUserScript(WKUserScript(source:"window.pocketSketchDocument = "+json+";",injectionTime:.atDocumentStart,forMainFrameOnly:true))
        }
        web=WKWebView(frame:window!.contentView!.bounds,configuration:config)
        web.autoresizingMask=[.width,.height];web.navigationDelegate=self;web.uiDelegate=self
        let host=NSHostingView(rootView:SketchView(state:state,web:web,command:{[weak self] action,value in self?.command(action,value)}))
        host.sizingOptions=[]
        window!.contentView=host;window!.contentMinSize=NSSize(width:620,height:400)
        let process=Process();process.executableURL=URL(fileURLWithPath:python)
        process.arguments=[resource.appendingPathComponent("serve.py").path,resource.appendingPathComponent("sketch").path]
        let output=Pipe();process.standardOutput=output;process.standardError=FileHandle.nullDevice
        do {
            try process.run();server=process
            DispatchQueue.global().async { [weak self] in
                let data=output.fileHandleForReading.availableData
                guard let port=String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines),Int(port) != nil else{return}
                DispatchQueue.main.async{self?.web.load(URLRequest(url:URL(string:"http://127.0.0.1:\(port)/convert/")!))}
            }
        }catch{showError(error)}
    }
    required init?(coder:NSCoder){fatalError()}
    func command(_ action:String,_ value:String){
        guard let data=try? JSONSerialization.data(withJSONObject:[action,value]),let args=String(data:data,encoding:.utf8) else{return}
        web.evaluateJavaScript("window.sketchCommand(..."+args+"); true"){[weak self] _,error in
            if let error=error{showError(error)}
            self?.window?.makeFirstResponder(self?.web)
        }
    }
    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage){
        guard message.frameInfo.isMainFrame,let body=message.body as? [String:Any] else{return}
        if body["ready"] != nil {state.ready=true}
        if let info=body["state"] as? [String:Any]{
            state.strokeSize=info["strokeSize"] as? String ?? "small"
            state.tool=info["tool"] as? String ?? "select";state.canUndo=info["canUndo"] as? Bool ?? false;state.canRedo=info["canRedo"] as? Bool ?? false
            state.selected=info["selected"] as? Int ?? 0;state.page=info["page"] as? String ?? "";state.pages=info["pages"] as? [[String:String]] ?? []
        }
        guard let document=body["document"] else{return}
        do {
            let data=try JSONSerialization.data(withJSONObject:document)
            try FileManager.default.createDirectory(at:documentURL.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:documentURL,options:.atomic)
        }catch{showError(error)}
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        if action.shouldPerformDownload{decisionHandler(.download);return}
        guard let url=action.request.url else{decisionHandler(.cancel);return}
        decisionHandler(url.host == "127.0.0.1" || url.scheme == "blob" || url.scheme == "data" ? .allow:.cancel)
    }
    func webView(_ webView:WKWebView,navigationAction:WKNavigationAction,didBecome download:WKDownload){download.delegate=self}
    func download(_ download:WKDownload,decideDestinationUsing response:URLResponse,suggestedFilename:String,completionHandler:@escaping(URL?)->Void){
        let panel=NSSavePanel();panel.nameFieldStringValue=suggestedFilename
        panel.beginSheetModal(for:window!){result in completionHandler(result == .OK ? panel.url:nil)}
    }
    func webView(_ webView:WKWebView,runOpenPanelWith parameters:WKOpenPanelParameters,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping([URL]?)->Void){
        let panel=NSOpenPanel();panel.allowsMultipleSelection=parameters.allowsMultipleSelection
        panel.beginSheetModal(for:window!){result in completionHandler(result == .OK ? panel.urls:nil)}
    }
    deinit{server?.terminate()}
}

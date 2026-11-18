import Cocoa
import WebKit
class Test:NSObject,NSApplicationDelegate,WKScriptMessageHandler,WKNavigationDelegate {
 var web:WKWebView!;var finished=false
 func applicationDidFinishLaunching(_ n:Notification){
  let c=WKWebViewConfiguration();c.userContentController.add(self,name:"save");web=WKWebView(frame:NSRect(x:0,y:0,width:600,height:400),configuration:c);web.navigationDelegate=self
  let code="window.addEventListener('error',e=>window.webkit.messageHandlers.save.postMessage({error:String(e.message)}));window.addEventListener('unhandledrejection',e=>window.webkit.messageHandlers.save.postMessage({error:String(e.reason)}));"
  c.userContentController.addUserScript(WKUserScript(source:code,injectionTime:.atDocumentStart,forMainFrameOnly:true))
  web.load(URLRequest(url:URL(string:CommandLine.arguments[1])!))
  DispatchQueue.main.asyncAfter(deadline:.now()+50){if !self.finished{print("TIMEOUT");exit(1)}}
 }
 func userContentController(_ u:WKUserContentController,didReceive m:WKScriptMessage){guard let d=m.body as? [String:Any] else{return}
  if let f=d["formats"] as? [String]{print("FORMATS",f.count);web.evaluateJavaScript("window.pocketConvert('test.txt','SGVsbG8gZnJvbSBQb2NrZXQu','pdf')"){_,e in if let e=e{print(e);exit(1)}}}
  if let b=d["data"] as? String,let data=Data(base64Encoded:b){try! data.write(to:URL(fileURLWithPath:CommandLine.arguments[2]));print("PASS",data.count);finished=true;exit(0)}
  if let e=d["error"]{print("ERROR",e)}
 }
}
let a=NSApplication.shared;let d=Test();a.delegate=d;a.setActivationPolicy(.prohibited);a.run()

import Cocoa
import SwiftUI

final class ConvertState:ObservableObject {
    @Published var file:URL?
    @Published var format=""
    @Published var busy=false
    @Published var formats=["png","jpg","webp","heic","pdf","mp4","mov","webm","mp3","wav","flac","gif"]
}
struct FormatField:NSViewRepresentable {
    @Binding var text:String
    var formats:[String]
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->NSComboBox {
        let field=NSComboBox();field.placeholderString="Output format";field.completes=true
        field.usesSingleLineMode=true;field.delegate=context.coordinator
        field.setAccessibilityLabel("Output format")
        field.setContentHuggingPriority(.defaultLow,for:.horizontal)
        return field
    }
    func updateNSView(_ field:NSComboBox,context:Context){
        context.coordinator.parent=self
        if context.coordinator.formats != formats {
            field.removeAllItems();field.addItems(withObjectValues:formats);context.coordinator.formats=formats
        }
        if field.stringValue != text {field.stringValue=text}
    }
    final class Coordinator:NSObject,NSComboBoxDelegate {
        var parent:FormatField;var formats=[String]()
        init(_ parent:FormatField){self.parent=parent}
        func controlTextDidChange(_ notification:Notification){if let field=notification.object as? NSComboBox{parent.text=field.stringValue}}
        func comboBoxSelectionDidChange(_ notification:Notification){
            if let field=notification.object as? NSComboBox,let value=field.objectValueOfSelectedItem as? String{parent.text=value}
        }
    }
}
struct ConvertView:View {
    @ObservedObject var state:ConvertState
    let choose:()->Void,convert:()->Void
    var body:some View {
        HStack(spacing:10){
            Button(action:choose){Text(state.file?.lastPathComponent ?? "Choose").lineLimit(1).truncationMode(.middle).frame(maxWidth:130)}
                .help(state.file?.path ?? "Open file")
            FormatField(text:$state.format,formats:state.formats).frame(width:160,height:26)
            if state.busy {ProgressView().controlSize(.small).frame(width:76)}
            else {Button("Convert",action:convert).keyboardShortcut(.defaultAction).disabled(state.file == nil || state.format.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}
        }
        .buttonStyle(.glass).controlSize(.regular).disabled(state.busy)
        .padding(14).frame(maxWidth:.infinity,maxHeight:.infinity)
        .glassEffect(.regular,in:.rect(cornerRadius:16))
    }
}
class ConvertPanel:Panel {
    let state=ConvertState()
    var engine:WebPanel!
    init(){
        super.init("Convert",420,58)
        let host=NSHostingView(rootView:ConvertView(state:state,choose:{},convert:{}));host.sizingOptions=[]
        host.rootView=ConvertView(state:state,choose:{[weak self] in self?.choose()},convert:{[weak self] in self?.start()})
        window!.contentView=host;window!.styleMask.remove(.resizable)
        window!.setContentSize(NSSize(width:420,height:58))
        engine=WebPanel();engine.web.removeFromSuperview();engine.web.frame=NSRect(x:0,y:0,width:1,height:1)
        engine.web.autoresizingMask=[];engine.web.alphaValue=0.01;engine.web.setAccessibilityHidden(true);host.addSubview(engine.web)
        engine.formatsLoaded={[weak self] formats in self?.state.formats=formats}
    }
    required init?(coder:NSCoder){fatalError()}
    func choose(){guard !state.busy else{return};if let file=pickFile(){state.file=file}}
    func finish(_ result:Result<[String:Any],Error>){
        state.busy=false
        switch result {
        case .success(let value):if let path=value["path"] as? String{NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])}
        case .failure(let error):showError(error)
        }
    }
    func start(){
        guard !state.busy,let file=state.file else{return}
        let format=state.format.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:". \n\t"))
        guard !format.isEmpty,let destination=pickFolder() else{return}
        state.busy=true
        worker("convert",["src":file.path,"ext":format,"directory":destination.path]){[weak self] result in
            guard let self=self else{return}
            switch result {
            case .success:self.finish(result)
            case .failure:self.engine.convertFile(file,directory:destination,ext:format){[weak self] result in self?.finish(result)}
            }
        }
    }
}

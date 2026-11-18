import SwiftUI
import WebKit

final class SketchState:ObservableObject {
    @Published var tool="select"
    @Published var strokeSize="small"
    @Published var canUndo=false
    @Published var canRedo=false
    @Published var selected=0
    @Published var pages=[[String:String]]()
    @Published var page=""
    @Published var ready=false
}
struct SketchCanvas:NSViewRepresentable {
    let web:WKWebView
    func makeNSView(context:Context)->WKWebView{web}
    func updateNSView(_ view:WKWebView,context:Context){}
}
struct SketchView:View {
    @ObservedObject var state:SketchState
    @State private var showingStrokeSize=false
    let web:WKWebView
    let command:(String,String)->Void
    let tools=[("select","cursorarrow","Select"),("draw","pencil.tip","Draw"),("erase","eraser","Erase"),("rectangle","rectangle","Rectangle"),("arrow","arrow.up.right","Arrow"),("text","textformat","Text"),("sticky","note.text","Note")]
    var body:some View {
        VStack(spacing:0){
            HStack(spacing:8){
                Menu {
                    ForEach(state.pages,id:\.self){page in
                        Button {command("page",page["id"] ?? "")} label:{
                            Label(page["name"] ?? "Page",systemImage:page["id"] == state.page ? "checkmark":"square")
                        }
                    }
                    Divider()
                    Button("New page"){command("newPage","")}
                } label:{Text(state.pages.first{$0["id"] == state.page}?["name"] ?? "Sketch").lineLimit(1).truncationMode(.tail).frame(maxWidth:130)}
                Spacer(minLength:8)
                Button {command("undo","")} label:{Image(systemName:"arrow.uturn.backward")}.help("Undo").disabled(!state.canUndo)
                Button {command("redo","")} label:{Image(systemName:"arrow.uturn.forward")}.help("Redo").disabled(!state.canRedo)
                Menu {
                    ForEach(["black","gray","white","red","orange","yellow","green","cyan","blue","indigo","violet"],id:\.self){color in
                        Button(color.capitalized){command("color",color)}
                    }
                } label:{Image(systemName:"paintpalette")}.help("Color")
                Button {showingStrokeSize.toggle()} label:{Image(systemName:"lineweight")}
                    .help("Stroke size").accessibilityLabel("Stroke size")
                    .popover(isPresented:$showingStrokeSize,arrowEdge:.bottom){
                        HStack(spacing:8){
                            ForEach(["small","medium","large"],id:\.self){size in
                                Button {
                                    command("size",size);showingStrokeSize=false
                                } label:{
                                    Capsule().fill(Color.primary)
                                        .frame(width:36,height:size == "small" ? 2 : size == "medium" ? 5 : 9)
                                        .frame(width:48,height:32)
                                }
                                .buttonStyle(.glass)
                                .tint(state.strokeSize == size ? Color.accentColor:nil)
                                .accessibilityLabel(size == "small" ? "Thin stroke" : size == "medium" ? "Medium stroke" : "Thick stroke")
                            }
                        }.padding(10)
                    }
                Menu {
                    Button("Zoom in"){command("zoomIn","")}
                    Button("Zoom out"){command("zoomOut","")}
                    Button("Fit drawing"){command("fit","")}
                    Divider()
                    Button("Export PNG"){command("export","png")}
                    Button("Export SVG"){command("export","svg")}
                } label:{Image(systemName:"ellipsis")}.help("Options")
            }.padding(.horizontal,12).frame(height:44).buttonStyle(.glass).disabled(!state.ready)
            SketchCanvas(web:web).frame(maxWidth:.infinity,maxHeight:.infinity)
            HStack(spacing:6){
                ForEach(tools,id:\.0){tool in
                    Button {command("tool",tool.0)} label:{Image(systemName:tool.1).frame(width:24,height:24)}
                        .tint(state.tool==tool.0 ? Color.accentColor:nil)
                        .buttonStyle(.glass).help(tool.2)
                }
                Menu {
                    Button("Ellipse"){command("tool","ellipse")}
                    Button("Triangle"){command("tool","triangle")}
                } label:{Image(systemName:"square.on.circle").frame(width:24,height:24)}.buttonStyle(.glass).help("More shapes")
                Button {command("image","")} label:{Image(systemName:"photo").frame(width:24,height:24)}.buttonStyle(.glass).help("Insert image")
                Button {command("delete","")} label:{Image(systemName:"trash").frame(width:24,height:24)}.buttonStyle(.glass).help("Delete selection").disabled(state.selected==0)
            }.padding(10).frame(maxWidth:.infinity).disabled(!state.ready)
        }
    }
}

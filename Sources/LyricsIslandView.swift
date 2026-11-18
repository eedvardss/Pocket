// Layout adapted from Lyrisland's Compact/Expanded/Full island views (GPL-3.0).
import SwiftUI

struct PocketIslandView:View {
    @ObservedObject var state:PocketLyricsState
    let control:(String)->Void
    let resize:()->Void
    let close:()->Void
    private var artSize:CGFloat{state.mode==0 ? 28:state.mode==1 ? 110:190}
    private func changeMode(_ mode:Int){withAnimation(.spring(response:0.35,dampingFraction:0.85)){state.mode=mode};resize()}
    private var artwork:some View {
        Group {
            if let image=state.artwork{Image(nsImage:image).resizable().aspectRatio(contentMode:.fill)}
            else{ZStack{Color.white.opacity(0.08);Image(systemName:"music.note").font(.system(size:artSize*0.35)).foregroundStyle(.white.opacity(0.5))}}
        }.frame(width:artSize,height:artSize).clipShape(RoundedRectangle(cornerRadius:state.mode==0 ? 5:12))
    }
    private var controls:some View {
        HStack(spacing:22){
            Button{control("previous track")}label:{Image(systemName:"backward.fill")}.help("Previous")
            Button{control("playpause")}label:{Image(systemName:state.playing ? "pause.fill":"play.fill").font(.title3)}.help("Play or pause")
            Button{control("next track")}label:{Image(systemName:"forward.fill")}.help("Next")
        }.buttonStyle(.plain).foregroundStyle(.white).disabled(!state.hasTrack)
    }
    private var header:some View {
        HStack(spacing:4){
            Text(state.title).fontWeight(.semibold)
            Text("— "+state.artist).foregroundStyle(.white.opacity(0.4))
            Spacer(minLength:0)
            Button{changeMode((state.mode+1)%3)}label:{Image(systemName:state.mode==2 ? "chevron.up":"chevron.down")}.help(state.mode==2 ? "Collapse":"Expand")
        }.font(.system(size:11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).buttonStyle(.plain)
    }
    var body:some View {
        HStack(spacing:state.mode==0 ? 8:14){
            VStack(spacing:8){
                artwork
                if state.mode==2 {
                    Text("LRCLIB").font(.system(size:9)).foregroundStyle(.white.opacity(0.4))
                    Text(state.title).font(.system(size:12,weight:.semibold)).lineLimit(1)
                    Text(state.artist).font(.system(size:11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    Spacer(minLength:6)
                    controls
                }
            }.frame(width:artSize)
            if state.mode==0 {
                Image(systemName:state.playing ? "waveform":"pause.fill").foregroundStyle(.green).font(.system(size:13))
                Text(state.current).font(.system(size:13,weight:.medium)).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
            }else if state.mode==1 {
                VStack(alignment:.leading,spacing:5){
                    header
                    Rectangle().fill(.white.opacity(0.15)).frame(height:0.5)
                    if state.lines.isEmpty{Text(state.current).font(.system(size:13)).foregroundStyle(.white.opacity(0.5)).frame(maxHeight:.infinity)}
                    else {
                        let index=state.currentIndex ?? 0
                        let start=max(0,min(index-2,state.lines.count-5))
                        ForEach(start..<min(state.lines.count,start+5),id:\.self){i in
                            Text(state.lines[i].text.isEmpty ? "♪":state.lines[i].text)
                                .font(.system(size:i==index ? 15:12,weight:i==index ? .bold:.regular))
                                .foregroundStyle(.white.opacity(i==index ? 1:abs(i-index)==1 ? 0.55:0.3))
                                .lineLimit(1).frame(height:20,alignment:.leading)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }else {
                VStack(spacing:8){
                    header
                    if state.lines.isEmpty{Text(state.current).foregroundStyle(.white.opacity(0.5)).frame(maxWidth:.infinity,maxHeight:.infinity)}
                    else {
                        ScrollViewReader{proxy in
                            ScrollView{
                                LazyVStack(alignment:.leading,spacing:16){
                                    ForEach(state.lines.indices,id:\.self){i in
                                        Text(state.lines[i].text.isEmpty ? "♪":state.lines[i].text)
                                            .font(.system(size:15,weight:i==state.currentIndex ? .bold:.medium))
                                            .foregroundStyle(.white.opacity(i==state.currentIndex ? 1:0.35))
                                            .frame(maxWidth:.infinity,alignment:.leading).id(i)
                                    }
                                }.padding(.vertical,80)
                            }.scrollIndicators(.hidden)
                            .onAppear{proxy.scrollTo(state.currentIndex ?? 0,anchor:.center)}
                            .onChange(of:state.currentIndex){_,index in withAnimation(.easeInOut(duration:0.3)){proxy.scrollTo(index ?? 0,anchor:.center)}}
                        }
                    }
                }
            }
        }
        .padding(.horizontal,24).padding(.vertical,12)
        .foregroundStyle(.white)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background{AttachedIslandShape(bottomRadius:24,inverseRadius:12).fill(.black)}
        .contentShape(AttachedIslandShape(bottomRadius:24,inverseRadius:12))
        .onTapGesture{if state.mode<2{changeMode(state.mode+1)}}
        .contextMenu{
            Button("Compact"){changeMode(0)}
            Button("Expanded"){changeMode(1)}
            Button("Full"){changeMode(2)}
            Divider()
            Button("Lyrics earlier (−0.5s)"){state.offset-=0.5}
            Button("Lyrics later (+0.5s)"){state.offset+=0.5}
            Button("Reset timing"){state.offset=0}
            Divider()
            Button("Hide lyrics",action:close)
        }
    }
}

import Cocoa
import SwiftUI

final class PocketLyricsState:ObservableObject {
    @Published var mode=0
    @Published var artwork:NSImage?
    @Published var lines=[PocketLyricLine]()
    @Published var currentIndex:Int?
    @Published var title="Spotify Lyrics"
    @Published var artist=""
    @Published var current="Play a song in Spotify"
    @Published var next=""
    @Published var playing=false
    @Published var hasTrack=false
    @Published var offset=0.0
}
final class PocketLyrics:NSObject {
    let state=PocketLyricsState()
    private var panel:NSPanel?
    private var timer:Timer?
    private var ticker:Timer?
    private var request:Task<Void,Never>?
    private var artworkRequest:Task<Void,Never>?
    private var active=false,busy=false
    private var generation=0
    private var track:PocketTrack?
    private var lines=[PocketLyricLine]()
    private var anchor=ProcessInfo.processInfo.systemUptime
    private var cache=[String:PocketLyricsResponse]()
    private var fetchedID:String?
    private let network=LyricsNetwork()
    private let queue=DispatchQueue(label:"Pocket.spotify")
    func toggle(){active ? stop():start()}
    func start(){
        guard !active else{panel?.orderFrontRegardless();return}
        active=true;generation+=1
        let p=NSPanel(contentRect:NSRect(x:0,y:0,width:420,height:150),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isReleasedWhenClosed=false;p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=true;p.level = .floating;p.hidesOnDeactivate=false
        p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary];p.isMovableByWindowBackground=true
        let host=NSHostingView(rootView:PocketIslandView(state:state,control:{[weak self] in self?.control($0)},resize:{[weak self] in self?.resize()},close:{[weak self] in self?.stop()}));host.sizingOptions=[];p.contentView=host
        if let screen=NSScreen.main{p.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX-210,y:screen.visibleFrame.maxY-162))}
        panel=p;state.mode=0;resize();p.orderFrontRegardless()
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] _ in self?.poll()}
        ticker=Timer.scheduledTimer(withTimeInterval:0.1,repeats:true){[weak self] _ in self?.updateLine()}
        poll()
    }
    func resize(){
        guard let panel=panel else{return}
        let sizes=[NSSize(width:380,height:54),NSSize(width:474,height:164),NSSize(width:564,height:364)]
        let size=sizes[state.mode]
        let screen=panel.screen ?? NSScreen.main
        let top=screen?.visibleFrame.maxY ?? panel.frame.maxY
        let center=screen?.visibleFrame.midX ?? panel.frame.midX
        panel.setFrame(NSRect(x:center-size.width/2,y:top-size.height,width:size.width,height:size.height),display:true,animate:true)
    }
    func stop(){artworkRequest?.cancel();artworkRequest=nil;active=false;generation+=1;timer?.invalidate();ticker?.invalidate();timer=nil;ticker=nil;request?.cancel();request=nil;fetchedID=nil;track=nil;lines=[];panel?.orderOut(nil);panel=nil}
    func control(_ command:String){
        guard ["playpause","previous track","next track"].contains(command) else{return}
        queue.async {
            let script=NSAppleScript(source:"if application id \"com.spotify.client\" is running then\ntell application id \"com.spotify.client\" to "+command+"\nend if")
            var error:NSDictionary?;script?.executeAndReturnError(&error)
        }
    }
    private func poll(){
        guard active,!busy else{return}
        guard NSRunningApplication.runningApplications(withBundleIdentifier:"com.spotify.client").isEmpty == false else{clear("Open Spotify to show lyrics");return}
        busy=true;let token=generation
        queue.async { [weak self] in
            // Return a typed list so punctuation and locale cannot corrupt metadata.
            let source="""
            with timeout of 3 seconds
                tell application id "com.spotify.client"
                    set t to current track
                    return {id of t, name of t, artist of t, album of t, duration of t, player position, (player state as string), artwork url of t}
                end tell
            end timeout
            """
            var error:NSDictionary?
            let result=NSAppleScript(source:source)?.executeAndReturnError(&error)
            var value:PocketTrack?
            if error==nil,let r=result,r.numberOfItems==8 {
                value=PocketTrack(id:r.atIndex(1)?.stringValue ?? "",title:r.atIndex(2)?.stringValue ?? "",artist:r.atIndex(3)?.stringValue ?? "",album:r.atIndex(4)?.stringValue ?? "",duration:Double(r.atIndex(5)?.int32Value ?? 0)/1000,position:r.atIndex(6)?.doubleValue ?? 0,playing:r.atIndex(7)?.stringValue=="playing")
            }
            let art=result?.atIndex(8)?.stringValue
            let denied=(error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue == -1743
            DispatchQueue.main.async {
                guard let self=self else{return};self.busy=false
                guard self.active,self.generation==token else{return}
                guard let value=value,!value.id.isEmpty else{
                    self.clear(denied ? "Allow Pocket → Spotify in Automation settings":"Play a song in Spotify")
                    if denied{self.timer?.invalidate();self.timer=nil}
                    return
                }
                if self.track?.id != value.id{self.loadArtwork(art,trackID:value.id)}
                self.accept(value)
            }
        }
    }
    private func loadArtwork(_ address:String?,trackID:String){
        artworkRequest?.cancel();state.artwork=nil
        guard let address=address,let url=URL(string:address),url.scheme=="https",url.host=="i.scdn.co" else{return}
        let token=generation
        artworkRequest=Task { [weak self] in
            guard let self=self else{return}
            do {
                let (data,response)=try await self.network.session.data(from:url)
                guard !Task.isCancelled,(response as? HTTPURLResponse)?.statusCode==200,data.count<5_000_000,let image=NSImage(data:data) else{return}
                await MainActor.run{if self.active,self.generation==token,self.track?.id==trackID{self.state.artwork=image}}
            }catch{}
        }
    }
    private func clear(_ message:String){
        artworkRequest?.cancel();state.artwork=nil;state.lines=[];state.currentIndex=nil
        request?.cancel();request=nil;track=nil;fetchedID=nil;lines=[]
        state.hasTrack=false;state.playing=false;state.title="Spotify Lyrics";state.artist="";state.current=message;state.next=""
    }
    private func accept(_ value:PocketTrack){
        let changed=track?.id != value.id
        track=value;anchor=ProcessInfo.processInfo.systemUptime
        if state.title != value.title{state.title=value.title};if state.artist != value.artist{state.artist=value.artist}
        if state.playing != value.playing{state.playing=value.playing};state.hasTrack=true
        if changed{lines=[];state.lines=[];state.currentIndex=nil;state.current="Finding lyrics…";state.next="";state.offset=0;request?.cancel()}
        if fetchedID != value.id {
            fetchedID=value.id
            if let cached=cache[value.id]{apply(cached);return}
            let token=generation
            request=Task { [weak self] in
                guard let self=self else{return}
                do {
                    let lyrics=try await self.network.fetch(value)
                    guard !Task.isCancelled else{return}
                    await MainActor.run {
                        guard self.active,self.generation==token,self.track?.id==value.id else{return}
                        if let lyrics=lyrics{if self.cache.count>=32{self.cache.removeAll()};self.cache[value.id]=lyrics;self.apply(lyrics)}
                        else{self.state.current="No synced lyrics found"}
                    }
                }catch{
                    guard !Task.isCancelled else{return}
                    await MainActor.run{if self.active,self.generation==token,self.track?.id==value.id{self.state.current="Lyrics unavailable — reopen to retry"}}
                }
            }
        }
        updateLine()
    }
    private func apply(_ lyrics:PocketLyricsResponse){
        lines=PocketLRC.parse(lyrics.syncedLyrics ?? "")
        state.lines=lines
        state.current=lyrics.instrumental==true ? "Instrumental":lines.isEmpty ? "No synced lyrics found":"♪"
        state.next="";updateLine()
    }
    private func updateLine(){
        guard active,let track=track,!lines.isEmpty else{return}
        let position=track.position+(track.playing ? ProcessInfo.processInfo.systemUptime-anchor:0)-state.offset
        let index=PocketLRC.index(lines,at:position)
        if state.currentIndex != index{state.currentIndex=index}
        let current=index.map{lines[$0].text.isEmpty ? "♪":lines[$0].text} ?? "♪"
        let nextIndex=(index ?? -1)+1
        let next=lines.indices.contains(nextIndex) ? lines[nextIndex].text:""
        if state.current != current{state.current=current};if state.next != next{state.next=next}
    }
}

// LRC timing and binary-search logic adapted from EurFelux/Lyrisland (GPL-3.0).
// See Licenses/Lyrisland-GPL-3.0.txt and LYRICS-REVIEW.md.
import Foundation

struct PocketLyricLine:Equatable {
    let time:Double
    let text:String
}
enum PocketLRC {
    static func parse(_ raw:String)->[PocketLyricLine] {
        let regex=try! NSRegularExpression(pattern:#"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]"#)
        let offsetRegex=try! NSRegularExpression(pattern:#"(?i)\[offset:([+-]?\d+)\]"#)
        var offset=0.0
        if let match=offsetRegex.firstMatch(in:raw,range:NSRange(raw.startIndex...,in:raw)),let range=Range(match.range(at:1),in:raw){offset=(Double(raw[range]) ?? 0)/1000}
        var lines=[PocketLyricLine]()
        for line in raw.components(separatedBy:.newlines){
            let matches=regex.matches(in:line,range:NSRange(line.startIndex...,in:line))
            guard let last=matches.last,let end=Range(last.range,in:line)?.upperBound else{continue}
            let text=String(line[end...]).trimmingCharacters(in:.whitespaces)
            for match in matches {
                let ns=line as NSString
                let minutes=Double(ns.substring(with:match.range(at:1))) ?? 0
                let seconds=Double(ns.substring(with:match.range(at:2))) ?? 0
                guard seconds<60 else{continue}
                var fraction=0.0
                if match.range(at:3).location != NSNotFound {let digits=ns.substring(with:match.range(at:3));fraction=(Double(digits) ?? 0)/pow(10,Double(digits.count))}
                lines.append(PocketLyricLine(time:max(0,minutes*60+seconds+fraction+offset),text:text))
            }
        }
        return lines.enumerated().sorted{$0.element.time == $1.element.time ? $0.offset<$1.offset:$0.element.time<$1.element.time}.map(\.element)
    }
    static func index(_ lines:[PocketLyricLine],at position:Double)->Int? {
        var low=0,high=lines.count
        while low<high{let mid=(low+high)/2;if lines[mid].time<=position{low=mid+1}else{high=mid}}
        return low>0 ? low-1:nil
    }
}
struct PocketTrack:Equatable {
    let id:String,title:String,artist:String,album:String
    let duration:Double,position:Double
    let playing:Bool
}
struct PocketLyricsResponse:Decodable {
    let trackName:String?
    let artistName:String?
    let duration:Double?
    let instrumental:Bool?
    let syncedLyrics:String?
    static func normalized(_ text:String)->String {
        text.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX")).components(separatedBy:CharacterSet.alphanumerics.inverted).filter{!$0.isEmpty}.joined(separator:" ")
    }
    func matches(_ track:PocketTrack)->Bool {
        guard let title=trackName,let artist=artistName,let duration=duration else{return false}
        return Self.normalized(title)==Self.normalized(track.title) && Self.normalized(artist)==Self.normalized(track.artist) && abs(duration-track.duration)<=3
    }
}
// Reject redirects: the lyrics feature only contacts this one HTTPS origin.
final class LyricsNetwork:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
    lazy var session:URLSession={
        let configuration=URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage=nil;configuration.urlCache=nil
        configuration.timeoutIntervalForRequest=12;configuration.timeoutIntervalForResource=20
        return URLSession(configuration:configuration,delegate:self,delegateQueue:nil)
    }()
    func fetch(_ track:PocketTrack) async throws->PocketLyricsResponse? {
        for path in ["get","search"] {
            var url=URLComponents(string:"https://lrclib.net/api/"+path)!
            url.queryItems=[URLQueryItem(name:"track_name",value:track.title),URLQueryItem(name:"artist_name",value:track.artist)]
            if path=="get"{url.queryItems! += [URLQueryItem(name:"album_name",value:track.album),URLQueryItem(name:"duration",value:String(Int(track.duration)))]}
            var request=URLRequest(url:url.url!);request.setValue("Pocket/0.1 (local lyrics utility)",forHTTPHeaderField:"User-Agent")
            let (data,response)=try await session.data(for:request)
            try Task.checkCancellation()
            guard let http=response as? HTTPURLResponse else{throw URLError(.badServerResponse)}
            if http.statusCode==404{continue}
            guard http.statusCode==200,data.count<2_000_000 else{throw URLError(.badServerResponse)}
            let decoder=JSONDecoder()
            let candidates=path=="get" ? [try decoder.decode(PocketLyricsResponse.self,from:data)]:try decoder.decode([PocketLyricsResponse].self,from:data)
            if let match=candidates.filter({$0.matches(track) && ($0.instrumental==true || $0.syncedLyrics != nil)}).min(by:{abs(($0.duration ?? 0)-track.duration)<abs(($1.duration ?? 0)-track.duration)}){return match}
        }
        return nil
    }
}

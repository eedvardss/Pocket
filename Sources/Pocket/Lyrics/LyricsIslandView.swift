// Layout adapted from Lyrisland's Compact/Expanded/Full island views (GPL-3.0).
import PocketCore
import SwiftUI

struct LyricsIslandView: View {
    @ObservedObject var state: LyricsState
    let control: (LyricsController.Command) -> Void
    let resize: () -> Void
    let close: () -> Void

    private var artSize: CGFloat {
        switch state.mode {
        case .compact: 28
        case .expanded: 110
        case .full: 190
        }
    }

    private func changeMode(_ mode: LyricsState.Mode) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { state.mode = mode }
        resize()
    }

    private func display(_ line: LyricLine) -> String {
        line.text.isEmpty ? "♪" : line.text
    }

    var body: some View {
        HStack(spacing: state.mode == .compact ? 8 : 14) {
            sidebar
            switch state.mode {
            case .compact: compactLine
            case .expanded: expandedLines
            case .full: fullLyrics
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AttachedIslandShape(bottomRadius: 24, inverseRadius: 12).fill(.black) }
        .contentShape(AttachedIslandShape(bottomRadius: 24, inverseRadius: 12))
        .onTapGesture { if state.mode != .full { changeMode(state.mode.next) } }
        .contextMenu { contextMenu }
    }

    // MARK: Pieces

    private var artwork: some View {
        Group {
            if let image = state.artwork {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.white.opacity(0.08)
                    Image(systemName: "music.note")
                        .font(.system(size: artSize * 0.35))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .frame(width: artSize, height: artSize)
        .clipShape(RoundedRectangle(cornerRadius: state.mode == .compact ? 5 : 12))
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            artwork
            if state.mode == .full {
                Text("LRCLIB").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
                Text(state.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(state.artist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                Spacer(minLength: 6)
                controls
            }
        }
        .frame(width: artSize)
    }

    private var controls: some View {
        HStack(spacing: 22) {
            Button { control(.previous) } label: { Image(systemName: "backward.fill") }
                .help("Previous")
            Button { control(.playPause) } label: {
                Image(systemName: state.playing ? "pause.fill" : "play.fill").font(.title3)
            }
            .help("Play or pause")
            Button { control(.next) } label: { Image(systemName: "forward.fill") }
                .help("Next")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .disabled(!state.hasTrack)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(state.title).fontWeight(.semibold)
            Text("— " + state.artist).foregroundStyle(.white.opacity(0.4))
            Spacer(minLength: 0)
            Button { changeMode(state.mode.next) } label: {
                Image(systemName: state.mode == .full ? "chevron.up" : "chevron.down")
            }
            .help(state.mode == .full ? "Collapse" : "Expand")
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.55))
        .lineLimit(1)
        .buttonStyle(.plain)
    }

    private var compactLine: some View {
        Group {
            Image(systemName: state.playing ? "waveform" : "pause.fill")
                .foregroundStyle(.green)
                .font(.system(size: 13))
            Text(state.current)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Five lines centred on the current one.
    private var expandedLines: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5)
            if state.lines.isEmpty {
                Text(state.current)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxHeight: .infinity)
            } else {
                let index = state.currentIndex ?? 0
                let start = max(0, min(index - 2, state.lines.count - 5))
                ForEach(start..<min(state.lines.count, start + 5), id: \.self) { i in
                    Text(display(state.lines[i]))
                        .font(.system(size: i == index ? 15 : 12, weight: i == index ? .bold : .regular))
                        .foregroundStyle(.white.opacity(i == index ? 1 : abs(i - index) == 1 ? 0.55 : 0.3))
                        .lineLimit(1)
                        .frame(height: 20, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// All lines, scrolling to keep the current one centred.
    private var fullLyrics: some View {
        VStack(spacing: 8) {
            header
            if state.lines.isEmpty {
                Text(state.current)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(state.lines.indices, id: \.self) { i in
                                Text(display(state.lines[i]))
                                    .font(.system(size: 15, weight: i == state.currentIndex ? .bold : .medium))
                                    .foregroundStyle(.white.opacity(i == state.currentIndex ? 1 : 0.35))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(i)
                            }
                        }
                        .padding(.vertical, 80)
                    }
                    .scrollIndicators(.hidden)
                    .onAppear { proxy.scrollTo(state.currentIndex ?? 0, anchor: .center) }
                    .onChange(of: state.currentIndex) { _, index in
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(index ?? 0, anchor: .center) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Compact") { changeMode(.compact) }
        Button("Expanded") { changeMode(.expanded) }
        Button("Full") { changeMode(.full) }
        Divider()
        Button("Lyrics earlier (−0.5s)") { state.offset -= 0.5 }
        Button("Lyrics later (+0.5s)") { state.offset += 0.5 }
        Button("Reset timing") { state.offset = 0 }
        Divider()
        Button("Hide lyrics", action: close)
    }
}

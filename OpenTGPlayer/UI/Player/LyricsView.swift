import SwiftUI

/// Synced lyrics: the line being sung is bright and stays near the top; tap a line to jump to it.
struct LyricsView: View {
    let song: Song
    @ObservedObject var clock: PlaybackClock

    @EnvironmentObject private var player: PlayerController
    @State private var lyrics: Lyrics?
    @State private var loading = false

    var body: some View {
        Group {
            switch lyrics {
            case .synced(let lines):
                SyncedLyrics(lines: lines, clock: clock)
            case .plain(let text):
                ScrollView(showsIndicators: false) {
                    Text(text)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 20)
                }
            case .disabled?:
                message("Enable Online Lyrics in Settings to look up this song.", retry: false)
            case .none?:
                message("No lyrics found for this song.", retry: true)
            case nil:
                VStack {
                    Spacer()
                    ProgressView().tint(.white)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .task(id: song.id) {
            lyrics = nil
            lyrics = await LyricsService.lyrics(for: song)
        }
    }

    private func message(_ text: String, retry: Bool) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Text(text).foregroundColor(Color.white.opacity(0.7))
            if retry {
                Button("Search Again") {
                    Task {
                        lyrics = nil
                        lyrics = await LyricsService.lyrics(for: song, refresh: true)
                    }
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct SyncedLyrics: View {
    let lines: [LyricLine]
    @ObservedObject var clock: PlaybackClock
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        // A little ahead, so a line lights up as it starts rather than just after.
        let active = LyricsService.activeIndex(in: lines, at: clock.time + 0.3)
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    Color.clear.frame(height: 30)
                    ForEach(lines) { line in
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundColor(Color.white.opacity(line.id == active ? 1 : 0.32))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .scaleEffect(line.id == active ? 1 : 0.97, anchor: .leading)
                            .animation(.easeOut(duration: 0.3), value: active)
                            .id(line.id)
                            .onTapGesture { player.seek(to: line.time) }
                    }
                    Color.clear.frame(height: 220)
                }
            }
            .onChange(of: active) { index in
                guard let index else { return }
                withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) {
                    proxy.scrollTo(index, anchor: UnitPoint(x: 0.5, y: 0.25))
                }
            }
            .onAppear {
                if let active { proxy.scrollTo(active, anchor: UnitPoint(x: 0.5, y: 0.25)) }
            }
        }
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                   .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
    }
}

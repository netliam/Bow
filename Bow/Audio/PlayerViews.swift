import BowModel
import GrimmoryAPI
import SwiftUI

/// The playing audiobook, small: cover, title and chapter, play and skip. Opens the full player. In the tab bar's
/// accessory on iPhone and iPad, and floating at the bottom of the window on a Mac.
struct MiniPlayer: View {
    @Environment(AudioPlayer.self) private var audio

    var body: some View {
        if let book = audio.book {
            HStack(spacing: 12) {
                Button { audio.isShowingPlayer = true } label: {
                    HStack(spacing: 10) {
                        CoverView(book: book)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(book.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(audio.currentChapter?.title ?? book.authors.first ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the player.")
                Group {
                    Button("Back 15 Seconds", systemImage: "gobackward.15") { audio.skip(seconds: -15) }
                    playButton
                    Button("Forward 30 Seconds", systemImage: "goforward.30") { audio.skip(seconds: 30) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.title3)
            }
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder private var playButton: some View {
        if audio.isLoading {
            ProgressView().controlSize(.small).frame(width: 24)
        } else {
            Button(audio.isPlaying ? "Pause" : "Play", systemImage: audio.isPlaying ? "pause.fill" : "play.fill") {
                audio.togglePlay()
            }
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 24)
        }
    }
}

/// The full player: cover, chapter, scrubber, controls, speed and chapters.
struct AudioPlayerView: View {
    @Environment(AudioPlayer.self) private var audio
    @Environment(\.dismiss) private var dismiss
    /// While dragging, the scrubber shows where it would go without moving playback yet.
    @State private var scrubbing: Double?
    @State private var showsChapters = false

    var body: some View {
        if let book = audio.book {
            VStack(spacing: 20) {
                HStack {
                    Button("Close", systemImage: "chevron.down") { dismiss() }
                    Spacer()
                    Button("Stop Playing", systemImage: "xmark") { audio.stop() }
                    if let audiobook = audio.audiobook, !audiobook.chapters.isEmpty {
                        Button("Chapters", systemImage: "list.bullet") { showsChapters = true }
                            .popover(isPresented: $showsChapters) { chapters(audiobook) }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)

                CoverView(book: book)
                    .frame(maxWidth: 280)
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                    .frame(maxHeight: .infinity)

                VStack(spacing: 4) {
                    Text(book.title)
                        .font(.system(.title2, design: .serif).weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(audio.currentChapter?.title ?? book.authors.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                    if let narrator = audio.audiobook?.narrator {
                        Text("Narrated by \(narrator)").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(2)

                if let problem = audio.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                scrubber
                controls
                speed
            }
            .padding(24)
            #if os(macOS)
            .frame(width: 420, height: 640)
            #endif
        }
    }

    private var scrubber: some View {
        let duration = max(Double(audio.durationMs), 1)
        let position = scrubbing ?? Double(audio.positionMs)
        return VStack(spacing: 4) {
            Slider(value: Binding(get: { position }, set: { scrubbing = $0 }), in: 0...duration) { editing in
                if !editing, let target = scrubbing {
                    audio.seek(to: Int64(target))
                    scrubbing = nil
                }
            }
            .disabled(audio.audiobook == nil)
            HStack {
                Text(Self.time(position))
                Spacer()
                Text("-" + Self.time(duration - position))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 36) {
            Button("Previous Chapter", systemImage: "backward.end.fill") { audio.skipChapter(forward: false) }
                .font(.title3)
            Button("Back 15 Seconds", systemImage: "gobackward.15") { audio.skip(seconds: -15) }
                .font(.title)
            if audio.isLoading {
                ProgressView().frame(width: 56, height: 56)
            } else {
                Button(audio.isPlaying ? "Pause" : "Play", systemImage: audio.isPlaying ? "pause.fill" : "play.fill") {
                    audio.togglePlay()
                }
                .font(.system(size: 44))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 56, height: 56)
                .keyboardShortcut(.space, modifiers: [])
            }
            Button("Forward 30 Seconds", systemImage: "goforward.30") { audio.skip(seconds: 30) }
                .font(.title)
            Button("Next Chapter", systemImage: "forward.end.fill") { audio.skipChapter(forward: true) }
                .font(.title3)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .disabled(audio.audiobook == nil)
    }

    private var speed: some View {
        @Bindable var audio = audio
        return Picker("Speed", selection: $audio.rate) {
            ForEach(AudioPlayer.rates, id: \.self) { Text("\($0.formatted())×").tag($0) }
        }
        .pickerStyle(.menu)
        .fixedSize()
    }

    private func chapters(_ audiobook: GrimmoryAudiobook) -> some View {
        List(audiobook.chapters, id: \.startMs) { chapter in
            Button {
                audio.go(to: chapter)
                showsChapters = false
            } label: {
                HStack {
                    Text(chapter.title)
                        .fontWeight(chapter == audio.currentChapter ? .semibold : .regular)
                    Spacer()
                    Text(Self.time(Double(chapter.startMs)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .frame(minWidth: 320, minHeight: 360)
        .presentationCompactAdaptation(.sheet)
    }

    /// 1:02:03, or 2:03 under an hour.
    static func time(_ ms: Double) -> String {
        let seconds = Duration.seconds(max(ms, 0) / 1000)
        return seconds.formatted(ms >= 3_600_000 ? .time(pattern: .hourMinuteSecond) : .time(pattern: .minuteSecond))
    }
}

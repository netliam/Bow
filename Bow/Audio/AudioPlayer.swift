import AVFoundation
import BowLibrary
import BowModel
import BowSync
import GrimmoryAPI
import MediaPlayer
import SwiftData
import SwiftUI

/// Plays one audiobook at a time, from its download or streamed from Grimmory, and keeps its place: saved here
/// every few seconds and sent to Grimmory, where the web player picks it up. Shows on the lock screen and in
/// Control Center, and keeps playing in the background on iPhone and iPad.
@MainActor
@Observable
final class AudioPlayer {
    private(set) var book: Book?
    private(set) var audiobook: GrimmoryAudiobook?
    private(set) var isPlaying = false
    private(set) var isLoading = false
    /// Where playback is in the whole book.
    private(set) var positionMs: Int64 = 0
    private(set) var problem: String?
    var isShowingPlayer = false
    var rate: Float = UserDefaults.standard.object(forKey: "audioRate") as? Float ?? 1 {
        didSet {
            UserDefaults.standard.set(rate, forKey: "audioRate")
            if isPlaying { player.rate = rate }
            updateNowPlaying()
        }
    }

    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]

    private let context: ModelContext
    private let librarySync: LibrarySync
    private let player = AVPlayer()
    private let storage = BookStorage.standard
    private var trackIndex = 0
    private var timeObserver: Any?
    private var endObserver: (any NSObjectProtocol)?
    private var lastSaved = Date.distantPast
    private var lastPushed = Date.distantPast
    private var artwork: MPMediaItemArtwork?
    /// Whether the current item already failed once and was asked for again.
    private var retried = false
    /// A new item is in and moving to its place: until then it reports 0:00, which isn't where the listener is.
    private var isSeeking = false

    init(context: ModelContext, librarySync: LibrarySync) {
        self.context = context
        self.librarySync = librarySync
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        setUpRemoteCommands()
    }

    var durationMs: Int64 { audiobook?.durationMs ?? 0 }
    var fraction: Double { durationMs > 0 ? Double(positionMs) / Double(durationMs) : 0 }

    var currentChapter: GrimmoryAudiobook.Chapter? {
        audiobook?.chapters.last { $0.startMs <= positionMs }
    }

    // MARK: Playing

    /// Starts `book` where it was left (here or on the server, whichever is newer), and opens the full player.
    func play(_ book: Book) async {
        isShowingPlayer = true
        // After a failed start nothing is loaded, so the same book starts over.
        if self.book?.id == book.id, player.currentItem != nil || isLoading {
            if !isPlaying { resume() }
            return
        }
        saveProgress(force: true)
        player.pause()
        self.book = book
        audiobook = nil
        problem = nil
        isLoading = true
        defer { isLoading = false }
        artwork = nil
        Task { await loadArtwork(for: book) }

        guard let audiobook = await loadAudiobook(for: book) else {
            problem = "Couldn't load this audiobook. Download it, or check your connection."
            return
        }
        guard self.book?.id == book.id else { return }  // Another book was started meanwhile.
        self.audiobook = audiobook
        let start = await startPosition(for: book, in: audiobook)
        guard self.book?.id == book.id else { return }
        await load(at: start)
        resume()
    }

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard book != nil, player.currentItem != nil else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player.playImmediately(atRate: rate)
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        isPlaying = false
        saveProgress(force: true)
        updateNowPlaying()
        Task { await librarySync.pushChanges(context.container) }
    }

    /// Stops and forgets the book, closing the mini player.
    func stop() {
        if isPlaying { pause() }
        player.replaceCurrentItem(with: nil)
        book = nil
        audiobook = nil
        isShowingPlayer = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func skip(seconds: Double) {
        seek(to: positionMs + Int64(seconds * 1000))
    }

    func seek(to target: Int64) {
        guard let audiobook else { return }
        let clamped = min(max(target, 0), max(audiobook.durationMs - 1, 0))
        positionMs = clamped
        let place = audiobook.track(at: clamped)
        if place.index == trackIndex, player.currentItem != nil {
            player.seek(to: CMTime(value: place.offsetMs, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            Task {
                await load(at: clamped)
                if isPlaying { player.playImmediately(atRate: rate) }
            }
        }
        saveProgress(force: true)
        updateNowPlaying()
    }

    func go(to chapter: GrimmoryAudiobook.Chapter) { seek(to: chapter.startMs) }

    func skipChapter(forward: Bool) {
        guard let chapters = audiobook?.chapters, !chapters.isEmpty else { return skip(seconds: forward ? 30 : -15) }
        let current = chapters.lastIndex { $0.startMs <= positionMs } ?? 0
        // Back goes to this chapter's start, or the one before if already near it.
        let target = forward ? current + 1 : (positionMs - chapters[current].startMs > 3000 ? current : current - 1)
        if chapters.indices.contains(target) { go(to: chapters[target]) }
    }

    // MARK: Loading

    /// Grimmory's description of the book, kept on disk so a downloaded audiobook plays offline.
    private func loadAudiobook(for book: Book) async -> GrimmoryAudiobook? {
        let cache = Self.cacheURL(for: book.id)
        if let remoteID = book.remoteID, let account = book.account, let client = GrimmoryAccounts.client(for: account),
           let fetched = try? await client.audiobook(bookID: remoteID) {
            try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(fetched).write(to: cache)
            return fetched
        }
        if let data = try? Data(contentsOf: cache), let cached = try? JSONDecoder().decode(GrimmoryAudiobook.self, from: data) {
            return cached
        }
        // Never opened online, but downloaded as one file: the file itself says how long it is.
        guard let file = localFiles(for: book)?.first, localFiles(for: book)?.count == 1,
              let duration = try? await AVURLAsset(url: file).load(.duration)
        else { return nil }
        let ms = Int64(duration.seconds * 1000)
        return GrimmoryAudiobook(durationMs: ms, folderBased: false, narrator: nil,
                                 tracks: [.init(index: 0, startMs: 0, durationMs: ms)], chapters: [])
    }

    private static func cacheURL(for bookID: UUID) -> URL {
        URL.cachesDirectory.appending(path: "Audiobooks/\(bookID.uuidString).json")
    }

    /// The downloaded audio: one file, or a folder's tracks in order.
    private func localFiles(for book: Book) -> [URL]? {
        guard let file = book.readableFile, file.downloadState == .downloaded, let path = file.localRelativePath
        else { return nil }
        let url = storage.url(forRelativePath: path)
        guard path.hasSuffix("/tracks") else { return [url] }
        let found = (try? FileManager.default.subpathsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        let audio = found.filter { !$0.hasPrefix("__MACOSX") && Self.audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        // In Grimmory's track order where the names match, else by name.
        let names = audiobook?.tracks.compactMap(\.fileName) ?? []
        let sorted = audio.sorted { a, b in
            let ia = names.firstIndex { a.hasSuffix($0) } ?? Int.max, ib = names.firstIndex { b.hasSuffix($0) } ?? Int.max
            return ia != ib ? ia < ib : a.localizedStandardCompare(b) == .orderedAscending
        }
        return sorted.map { url.appending(path: $0) }
    }

    private static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "mp4", "wav", "flac", "aiff", "caf"]

    /// The local position, or the server's when it's clearly newer.
    private func startPosition(for book: Book, in audiobook: GrimmoryAudiobook) async -> Int64 {
        var server: GrimmoryAudiobookProgress?
        if let remoteID = book.remoteID, let account = book.account, let client = GrimmoryAccounts.client(for: account) {
            server = try? await client.audiobookProgress(bookID: remoteID)
        }
        return GrimmoryAudiobookProgress.startPosition(local: book.progress?.audioPosition?.positionMs,
                                                       localTime: book.progress?.updatedAt, server: server)
    }

    /// Puts the track holding `position` in the player and seeks to it.
    private func load(at position: Int64) async {
        guard let book, let audiobook else { return }
        let place = audiobook.track(at: position)
        trackIndex = place.index
        positionMs = position

        let asset: AVURLAsset
        if let files = localFiles(for: book), !files.isEmpty {
            asset = AVURLAsset(url: files[min(audiobook.folderBased ? place.index : 0, files.count - 1)])
        } else if let remoteID = book.remoteID, let account = book.account,
                  let client = GrimmoryAccounts.client(for: account),
                  let stream = try? await client.audiobookStream(bookID: remoteID,
                                                                 trackIndex: audiobook.folderBased ? place.index : nil) {
            asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        } else {
            problem = "This audiobook isn't downloaded, and the server can't be reached."
            return
        }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain  // Clear speech at faster rates.
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        isSeeking = true
        defer { isSeeking = false }
        player.replaceCurrentItem(with: item)
        await player.seek(to: CMTime(value: place.offsetMs, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        problem = nil
        updateNowPlaying()
    }

    private func trackEnded() {
        guard let audiobook else { return }
        if audiobook.folderBased, audiobook.tracks.contains(where: { $0.index == trackIndex + 1 }),
           let next = audiobook.tracks.first(where: { $0.index == trackIndex + 1 }) {
            Task {
                await load(at: next.startMs)
                player.playImmediately(atRate: rate)
            }
        } else {
            positionMs = audiobook.durationMs
            pause()
        }
    }

    private func tick(_ time: CMTime) {
        guard let audiobook, player.currentItem != nil, time.isNumeric, !isSeeking else { return }
        let start = audiobook.folderBased ? (audiobook.tracks.first { $0.index == trackIndex }?.startMs ?? 0) : 0
        positionMs = start + Int64(time.seconds * 1000)
        if isPlaying, player.currentItem?.status == .failed {
            if retried {
                isPlaying = false
                problem = "Playback stopped. Check your connection, or download the audiobook."
                updateNowPlaying()
            } else {
                // Most likely a stream whose token ran out: ask again, once, at the same place.
                retried = true
                Task { await load(at: positionMs); player.playImmediately(atRate: rate) }
            }
            return
        }
        if player.timeControlStatus == .playing { retried = false }
        saveProgress(force: false)
    }

    // MARK: Progress

    /// Saves the place every 15 seconds while playing, and at once on pause and seek; queued for Grimmory too.
    private func saveProgress(force: Bool) {
        guard let book, let audiobook, audiobook.durationMs > 0 else { return }
        guard force || Date.now.timeIntervalSince(lastSaved) >= 15 else { return }
        lastSaved = .now
        let progress = book.progress ?? {
            let progress = ReadingProgress(book: book, fraction: 0)
            context.insert(progress)
            return progress
        }()
        let place = audiobook.track(at: positionMs)
        progress.fraction = min(Double(positionMs) / Double(audiobook.durationMs), 1)
        progress.audioPosition = (positionMs, audiobook.folderBased ? place.index : nil,
                                  audiobook.folderBased ? place.offsetMs : nil)
        progress.updatedAt = .now
        BookOutbox.enqueue(.progress, bookID: book.id, in: context)
        try? context.save()
        // Sent once a minute while playing too, so other devices keep up during a long listen.
        if Date.now.timeIntervalSince(lastPushed) >= 60 {
            lastPushed = .now
            Task { await librarySync.pushChanges(context.container) }
        }
    }

    // MARK: Lock screen and Control Center

    private func loadArtwork(for book: Book) async {
        guard let image = await CoverView.image(for: book), self.book?.id == book.id else { return }
        artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        guard let book else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapter?.title ?? book.title,
            MPMediaItemPropertyAlbumTitle: book.title,
            MPMediaItemPropertyArtist: book.authors.joined(separator: ", "),
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlay() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(seconds: 30) }; return .success }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(seconds: -15) }; return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: Int64(event.positionTime * 1000)) }
            return .success
        }
    }
}

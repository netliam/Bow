import Foundation

/// An audiobook's tracks and chapters, as Grimmory describes it. Codable so Bow can keep a copy for offline play.
public struct GrimmoryAudiobook: Codable, Sendable, Equatable {
    public struct Track: Codable, Sendable, Equatable {
        public var index: Int
        public var title: String?
        public var fileName: String?
        /// Where the track starts in the whole book.
        public var startMs: Int64
        public var durationMs: Int64

        public init(index: Int, title: String? = nil, fileName: String? = nil, startMs: Int64, durationMs: Int64) {
            self.index = index
            self.title = title
            self.fileName = fileName
            self.startMs = startMs
            self.durationMs = durationMs
        }
    }

    public struct Chapter: Codable, Sendable, Equatable {
        public var title: String
        public var startMs: Int64
        public var endMs: Int64
    }

    public var durationMs: Int64
    /// One audio file per track (a folder of MP3s, say), rather than one file for the whole book.
    public var folderBased: Bool
    public var narrator: String?
    public var tracks: [Track]
    public var chapters: [Chapter]

    public init(durationMs: Int64, folderBased: Bool, narrator: String?, tracks: [Track], chapters: [Chapter]) {
        self.durationMs = durationMs
        self.folderBased = folderBased
        self.narrator = narrator
        self.tracks = tracks
        self.chapters = chapters
    }

    /// The track playing at `positionMs` in the whole book, and the position within it.
    public func track(at positionMs: Int64) -> (index: Int, offsetMs: Int64) {
        guard folderBased, let track = tracks.last(where: { $0.startMs <= positionMs }) else { return (0, positionMs) }
        return (track.index, positionMs - track.startMs)
    }
}

/// Where a listener is in an audiobook, as Grimmory stores it.
public struct GrimmoryAudiobookProgress: Sendable, Equatable {
    public var positionMs: Int64
    /// 0–100.
    public var percentage: Double
    /// When the server last recorded listening (the book's `lastReadTime`).
    public var lastReadTime: Date?

    /// Where to start: this device's place (`local`, saved at `localTime`), or the server's when it's clearly
    /// newer. This device's own sends also move the server's time, so it needs a margin, as for books.
    public static func startPosition(local: Int64?, localTime: Date?, server: GrimmoryAudiobookProgress?) -> Int64 {
        guard let server else { return local ?? 0 }
        guard let local else { return server.positionMs }
        if let serverTime = server.lastReadTime, serverTime > (localTime ?? .distantPast).addingTimeInterval(60) {
            return server.positionMs
        }
        return local
    }
}

extension GrimmoryClient {
    // MARK: Audiobooks

    public func audiobook(bookID: Int64) async throws -> GrimmoryAudiobook {
        let output = try await unwrapped { try await client.getAudiobookInfo(path: .init(bookId: bookID)) }
        guard case .ok(let ok) = output else { throw GrimmoryError(status: statusCode(of: output)) }
        let dto = try ok.body.json
        let tracks = (dto.tracks ?? []).enumerated().map { offset, track in
            GrimmoryAudiobook.Track(index: track.index.map(Int.init) ?? offset, title: track.title,
                                    fileName: track.fileName, startMs: track.cumulativeStartMs ?? 0,
                                    durationMs: track.durationMs ?? 0)
        }
        let chapters = (dto.chapters ?? []).enumerated().map { offset, chapter in
            GrimmoryAudiobook.Chapter(title: chapter.title ?? "Chapter \(offset + 1)", startMs: chapter.startTimeMs ?? 0,
                                      endMs: chapter.endTimeMs ?? (chapter.startTimeMs ?? 0) + (chapter.durationMs ?? 0))
        }
        return GrimmoryAudiobook(durationMs: dto.durationMs ?? tracks.reduce(0) { $0 + $1.durationMs },
                                 folderBased: dto.folderBased ?? false, narrator: dto.narrator,
                                 tracks: tracks, chapters: chapters)
    }

    /// A request for the whole audiobook, or one track of a folder-based one, for `AVPlayer` to stream with range
    /// requests. Grimmory reads the token from the query (as its web player's `<audio>` can't send headers); the
    /// header is there too for proxies that want it.
    /// shortcut: the token is fixed for the request, so a stream that outlives it fails mid-book; the player then
    /// asks for a fresh one at the same position.
    public func audiobookStream(bookID: Int64, trackIndex: Int?) async throws -> (url: URL, headers: [String: String]) {
        let token = try await session.validAccessToken()
        var components = URLComponents(url: serverURL.appending(path: "api/v1/audiobooks/\(bookID)/stream"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "token", value: token)]
            + (trackIndex.map { [URLQueryItem(name: "trackIndex", value: String($0))] } ?? [])
        guard let url = components?.url else { throw URLError(.badURL) }
        return (url, ["Authorization": "Bearer \(token)"])
    }

    public func audiobookProgress(bookID: Int64) async throws -> GrimmoryAudiobookProgress? {
        let output = try await unwrapped { try await client.getBookProgress(path: .init(bookId: bookID)) }
        guard case .ok(let ok) = output else { throw GrimmoryError(status: statusCode(of: output)) }
        let dto = try ok.body.json
        guard let audio = dto.audiobookProgress else { return nil }
        return GrimmoryAudiobookProgress(positionMs: audio.positionMs, percentage: Double(audio.percentage),
                                         lastReadTime: dto.lastReadTime)
    }

    /// Records where the listener is: in the whole book, and in the track for folder-based audiobooks.
    public func updateAudiobookProgress(bookID: Int64, positionMs: Int64, trackIndex: Int?, trackPositionMs: Int64?,
                                        percentage: Double) async throws {
        let progress = Components.Schemas.AudiobookProgress(
            percentage: Float(min(max(percentage, 0), 100)), positionMs: positionMs,
            trackIndex: trackIndex.map(Int32.init), trackPositionMs: trackPositionMs
        )
        let output = try await unwrapped {
            try await client.updateBookProgress(path: .init(bookId: bookID), body: .json(.init(audiobookProgress: progress)))
        }
        guard case .ok = output else { throw GrimmoryError(status: statusCode(of: output)) }
    }
}

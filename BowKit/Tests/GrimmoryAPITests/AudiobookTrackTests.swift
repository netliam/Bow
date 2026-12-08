import Foundation
import Testing
@testable import GrimmoryAPI

struct AudiobookTrackTests {
    private let book = GrimmoryAudiobook(
        durationMs: 300, folderBased: true, narrator: nil,
        tracks: [.init(index: 0, startMs: 0, durationMs: 100), .init(index: 1, startMs: 100, durationMs: 200)],
        chapters: [])

    @Test func findsTheTrackAndTheOffsetInIt() {
        #expect(book.track(at: 0) == (0, 0))
        #expect(book.track(at: 99) == (0, 99))
        #expect(book.track(at: 100) == (1, 0))
        #expect(book.track(at: 250) == (1, 150))
    }

    @Test func singleFileBooksAreOneTrack() {
        var single = book
        single.folderBased = false
        #expect(single.track(at: 250) == (0, 250))
    }

    @Test func startsAtTheServersPlaceOnlyWhenItIsClearlyNewer() {
        let now = Date()
        func server(_ ms: Int64, _ time: Date?) -> GrimmoryAudiobookProgress {
            GrimmoryAudiobookProgress(positionMs: ms, percentage: 0, lastReadTime: time)
        }
        let start = GrimmoryAudiobookProgress.startPosition
        #expect(start(nil, nil, nil) == 0)
        #expect(start(500, now, nil) == 500)  // Offline.
        #expect(start(nil, nil, server(900, nil)) == 900)  // Never played here.
        #expect(start(500, now, server(900, now.addingTimeInterval(30))) == 500)  // Likely this device's own send.
        #expect(start(500, now, server(900, now.addingTimeInterval(120))) == 900)  // Listened elsewhere since.
        #expect(start(500, now, server(900, nil)) == 500)
    }
}

import BowLibrary
import BowModel
import SwiftData
import SwiftUI

/// Sample books, a local and a server account, and the app's shared objects, for `#Preview`.
/// Nothing here reaches a server or the user's library: the store is in memory.
@MainActor
final class PreviewData {
    static let shared = PreviewData()

    let container: ModelContainer
    let books: [Book]
    let librarySync = LibrarySync()
    let authors = AuthorDirectory()
    let readingStats = ReadingStatsStore()
    let downloads: DownloadCenter
    let importer: LocalImporter
    let intake: BookIntake

    private final class IdleTransfer: FileTransfer {
        func setHandler(_ handler: @escaping @Sendable (TransferEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) {}
        func cancel(id: UUID) {}
        func activeIDs() async -> Set<UUID> { [] }
    }

    private init() {
        // A store that can't open leaves previews with nothing to show.
        let container = try! BowStore.makeContainer(inMemory: true)  // swiftlint:disable:this force_try
        let context = container.mainContext

        let server = Account(kind: .grimmory, displayName: "Home", serverURL: URL(string: "https://books.example.com"),
                             username: "reader")
        let local = Account(kind: .local, displayName: "On This Device")
        context.insert(server)
        context.insert(local)

        // Title, authors, series, number, read status, fraction read, downloaded.
        let samples: [(String, [String], String?, Double?, String?, Double, Bool)] = [
            ("The Long Way to a Small, Angry Planet", ["Becky Chambers"], "Wayfarers", 1, "READING", 0.42, true),
            ("A Closed and Common Orbit", ["Becky Chambers"], "Wayfarers", 2, "UNREAD", 0, false),
            ("Record of a Spaceborn Few", ["Becky Chambers"], "Wayfarers", 3, "READ", 1, true),
            ("Piranesi", ["Susanna Clarke"], nil, nil, "READING", 0.8, true),
            ("The Dispossessed", ["Ursula K. Le Guin"], "Hainish Cycle", 5, "UNREAD", 0, false),
            ("A very long title that goes on and on to see how it truncates in a tile", ["An Author", "A Co-Author"],
             nil, nil, nil, 0.1, true),
        ]
        var books: [Book] = []
        for (index, sample) in samples.enumerated() {
            let book = Book(account: index == 5 ? local : server, remoteID: index == 5 ? nil : Int64(index + 1),
                            title: sample.0, authors: sample.1)
            book.seriesName = sample.2
            book.seriesNumber = sample.3
            book.readStatus = sample.4
            book.addedOn = Date(timeIntervalSinceNow: -Double(index) * 86_400)
            context.insert(book)

            let file = BookFile(book: book, format: .epub, remoteFileID: Int64(index + 1), fileName: "\(index).epub")
            file.downloadState = sample.6 ? .downloaded : .remote
            context.insert(file)

            if sample.5 > 0 {
                let progress = ReadingProgress(book: book, fraction: sample.5,
                                               updatedAt: Date(timeIntervalSinceNow: -Double(index) * 3_600))
                context.insert(progress)
            }
            books.append(book)
        }
        try? context.save()

        self.container = container
        self.books = books
        self.downloads = DownloadCenter(context: context, transfer: IdleTransfer()) { _ in nil }
        self.importer = LocalImporter(context: context)
        self.intake = BookIntake(context: context, importer: importer)
    }
}

extension View {
    /// The in-memory store and every environment object the app's screens read.
    @MainActor func previewEnvironment() -> some View {
        let data = PreviewData.shared
        return modelContainer(data.container)
            .environment(data.librarySync)
            .environment(data.authors)
            .environment(data.readingStats)
            .environment(data.downloads)
            .environment(data.importer)
            .environment(data.intake)
            .environment(AppActions())
    }
}

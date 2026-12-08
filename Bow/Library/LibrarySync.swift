import BowModel
import BowSync
import GrimmoryAPI
import SwiftData
import SwiftUI

@Observable
final class LibrarySync {
    private(set) var isSyncing = false
    /// A sync problem worth telling the user about, e.g. an account that was signed out.
    var problem: String?

    private var isPushing = false
    /// A push was asked for while one was running: changes queued since then weren't in its list.
    private var needsAnotherPush = false

    /// Sends changes waiting in the outbox (reading positions, read status, ratings, annotations, shelves). Runs
    /// before every catalog pull, so what comes back already includes this device's changes.
    func pushChanges(_ container: ModelContainer) async {
        guard !isPushing else {
            needsAnotherPush = true
            return
        }
        isPushing = true
        defer { isPushing = false }
        repeat {
            needsAnotherPush = false
            await pushOnce(container)
        } while needsAnotherPush
    }

    private func pushOnce(_ container: ModelContainer) async {
        var clients: [UUID: GrimmoryClient] = [:]
        for account in (try? container.mainContext.fetch(FetchDescriptor<Account>())) ?? [] {
            clients[account.id] = GrimmoryAccounts.client(for: account)
        }
        let destinations = clients
        _ = await OutboxPusher(modelContainer: container).pushPending(to: { destinations[$0] })
        // In the main context, where the reader edits them (see `AnnotationSyncer`).
        _ = await AnnotationSyncer(context: container.mainContext).pushPending(to: { destinations[$0] })
        _ = await ShelfSyncer(context: container.mainContext).pushPending(to: { destinations[$0] })
        await PDFAnnotationSyncer(context: container.mainContext).pushAll(to: { destinations[$0] })
        _ = await ReadingSessionPusher(modelContainer: container).pushPending(to: { destinations[$0] })
    }

    /// Saves a change to a book's status or rating and sends it.
    func queue(_ kind: BookOutbox.Kind, for book: Book, in context: ModelContext) {
        BookOutbox.enqueue(kind, bookID: book.id, in: context)
        try? context.save()
        Task { await pushChanges(context.container) }
    }

    func syncAll(_ container: ModelContainer) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        await pushChanges(container)
        let accounts = (try? container.mainContext.fetch(FetchDescriptor<Account>())) ?? []
        problem = nil  // Once, so one server's success doesn't hide another's problem.
        for account in accounts {
            guard let client = GrimmoryAccounts.client(for: account) else { continue }
            do {
                _ = try await CatalogSyncer(modelContainer: container).sync(accountID: account.id, from: client)
                // After the catalog, so the books shelves point at exist. In the main context, where the detail
                // page changes a book's shelves (see `ShelfSyncer`).
                _ = try await ShelfSyncer(context: container.mainContext).pull(accountID: account.id, from: client)
            } catch GrimmoryError.signedOut {
                problem = "You've been signed out of \(account.displayName). Remove the server and add it again to sign back in."
            } catch GrimmoryError.webPageInsteadOfAPI {
                problem = "\(account.displayName) answered with a web page. If it's behind a sign-in proxy, its session may have expired."
            } catch {
                problem = "Couldn't update \(account.displayName): \(error.localizedDescription)"
            }
        }
    }
}

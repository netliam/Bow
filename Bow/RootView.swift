import BowLibrary
import BowModel
import BowSync
import GrimmoryAPI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Bow's places: Home (what to read next), Library (everything), Stats and Search, plus, in the iPad and Mac
/// sidebar, series, authors and your Grimmory shelves, as Grimmory's web sidebar has them. Tabs on iPhone.
struct RootView: View {
    enum Tab: Hashable { case home, library, stats, search, series, authors, shelf(UUID) }

    @Environment(\.modelContext) private var modelContext
    @Environment(LibrarySync.self) private var librarySync
    @Environment(BookIntake.self) private var intake
    @Environment(AudioPlayer.self) private var audio
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query(sort: \Shelf.name) private var shelves: [Shelf]

    @State private var tab: Tab = .home
    #if os(macOS)
    @State private var stacks = PageStacks<Tab>()
    /// Where a book's cover flies from its tile into its card.
    @Namespace private var cardSpace
    #endif
    @State private var actions = AppActions()
    /// Each tab's pages, kept here so that on a Mac, where the reader replaces the tabs, closing it returns to the book.
    @State private var paths: [Tab: NavigationPath] = [:]

    var body: some View {
        #if os(macOS)
        // The reader takes over the whole window. The tabs have to go: even hidden, they keep their sidebar button
        // and toolbar items in the title bar.
        // The window slides between them (`AppActions.slideWindow`), which SwiftUI's transitions can't do for the
        // AppKit views in the tabs and the reader.
        Group {
            if let book = actions.readerBook {
                NavigationStack { ReaderScreen(book: book) }
            } else {
                tabs
            }
        }
        .environment(actions)
        .frame(minWidth: 760, minHeight: 560)
        #else
        tabs
        #endif
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Home", systemImage: "house", value: Tab.home) {
                tabStack(.home) {
                    HomeView()
                }
            }
            SwiftUI.Tab("Library", systemImage: "books.vertical", value: Tab.library) {
                tabStack(.library) {
                    LibraryTab()
                }
            }
            SwiftUI.Tab("Stats", systemImage: "chart.line.uptrend.xyaxis", value: Tab.stats) {
                tabStack(.stats) {
                    StatsView()
                }
            }
            SwiftUI.Tab(value: Tab.search, role: .search) {
                #if os(macOS)
                tabStack(.search) { SearchTab() }
                #else
                SearchTab().pageAppear()
                #endif
            }
            // Sidebar only: hidden tabs would still fill a "More" tab on iPhone, where the Library chips reach these.
            if sizeClass == .regular {
                TabSection("Browse") {
                    collectionTab(.series, value: .series)
                    collectionTab(.authors, value: .authors)
                }
                .defaultVisibility(.hidden, for: .tabBar)
            }
            if sizeClass == .regular, !shelves.isEmpty {
                TabSection("Shelves") {
                    ForEach(sortedShelves) { shelf in
                        SwiftUI.Tab(shelf.name, systemImage: ShelfIcon.symbol(for: shelf), value: Tab.shelf(shelf.id)) {
                            tabStack(.shelf(shelf.id)) {
                                LibraryContent(filter: .shelf(shelf.id), title: shelf.name) { EmptyView() }
                            }
                        }
                        .badge(shelf.books.count(where: { !$0.isRemovedOnServer }))
                    }
                }
                .defaultVisibility(.hidden, for: .tabBar)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        #if os(iOS)
        .tabViewBottomAccessory(isEnabled: audio.book != nil) { MiniPlayer() }
        #endif
        .sheet(isPresented: Binding(get: { audio.isShowingPlayer }, set: { audio.isShowingPlayer = $0 })) {
            AudioPlayerView()
        }
        .tabViewSidebarBottomBar {
            AccountButton(showsName: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .fileImporter(isPresented: $actions.isImporting, allowedContentTypes: Self.bookTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { intake.receive(urls) }
        }
        .sheet(isPresented: .init(get: { !intake.staged.isEmpty }, set: { if !$0 { intake.clear() } })) {
            AddBooksSheet()
                .sheetSize()
        }
        .sheet(isPresented: $actions.isAddingServer) {
            AddServerView { _ in
                tab = .home
                Task { await librarySync.syncAll(modelContext.container) }
            }
        }
        .sheet(isPresented: $actions.isShowingAccounts) {
            AccountsView()
                .sheetSize()
        }
        .task { await librarySync.syncAll(modelContext.container) }
        #if os(iOS)
        .fullScreenCover(item: Binding(get: { actions.readerBook }, set: { if $0 == nil { actions.closeReader() } })) {
            ReaderScreen(book: $0)
        }
        #endif
        // Outermost, so the sheets above get it too: a sheet's content reads the environment where it's attached.
        .environment(actions)
    }
}

extension RootView {
    /// A tab's navigation. A Mac slides its own pages (`MacPageStack`); iOS has a `NavigationStack`, which does.
    @ViewBuilder private func tabStack<Root: View>(_ tab: Tab, @ViewBuilder root: () -> Root) -> some View {
        #if os(macOS)
        let stack = stacks[tab]
        NavigationStack {
            MacPageStack(stack: stack) { root().pageAppear() } page: { bookPage($0) }
        }
        .overlay(alignment: .bottom) {
            if audio.book != nil {
                MiniPlayer()
                    .frame(maxWidth: 520, minHeight: 52)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: audio.book?.id)
        // In the tab, so the card leaves the sidebar uncovered.
        .overlay {
            BookCardOverlay(card: actions.card, space: cardSpace)
        }
        .environment(stack)
        .environment(\.bookCardSpace, cardSpace)
        #else
        NavigationStack(path: path(tab)) { root().bookDestinations() }
        #endif
    }

    #if os(macOS)
    @ViewBuilder private func bookPage(_ value: AnyHashable) -> some View {
        if let book = value.base as? Book {
            BookDetailView(book: book)
        } else if let collection = value.base as? BookCollection {
            CollectionView(collection: collection)
        } else if let filter = value.base as? LibraryFilter {
            LibraryContent(filter: filter, title: filter.title)
        }
    }
    #endif

    private func path(_ tab: Tab) -> Binding<NavigationPath> {
        Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
    }

    /// Regular shelves first, then magic ones, each by name, as Grimmory lists them.
    private var sortedShelves: [Shelf] {
        shelves.filter { $0.account?.kind == .grimmory }
            .sorted { ($0.kind == .regular ? 0 : 1, $0.name) < ($1.kind == .regular ? 0 : 1, $1.name) }
    }

    private func collectionTab(_ filter: LibraryFilter, value: Tab) -> some TabContent<Tab> {
        SwiftUI.Tab(filter.title, systemImage: filter.symbol, value: value) {
            tabStack(value) {
                LibraryContent(filter: filter, title: filter.title) { EmptyView() }
            }
        }
    }

    /// What the file picker offers: EPUBs, plus PDFs and comics when there's a server to upload them to.
    static var bookTypes: [UTType] {
        [.epub, .pdf] + ["cbz", "cbr", "cb7"].compactMap { UTType(filenameExtension: $0) }
    }
}

/// App-wide actions any screen can start: adding a server, importing files, managing accounts.
@Observable
final class AppActions {
    var isAddingServer = false
    var isImporting = false
    var isShowingAccounts = false
    /// The book open in the reader: on a Mac in place of the window's content, elsewhere over the whole screen.
    private(set) var readerBook: Book?
    /// The book card over the window on a Mac.
    private(set) var card: Card?

    struct Card {
        var books: [Book]
        var index: Int
        /// Which way the last arrow went, for the slide.
        var forward = true
        /// The link whose cover flew out of its tile, and flies back on close; nil once the arrows move on. The link,
        /// not the book, since a book can show in several rows at once.
        var heroLink: UUID?
        /// The flying cover has reached the card, which now draws its own.
        var landed = false
        /// The card is going away and the cover flying home.
        var closing = false
        var book: Book { books[index] }
    }

    func openReader(_ book: Book) {
        slideWindow(opening: true)
        card = nil
        readerBook = book
    }

    /// Opens `book`'s card; `books` is the row it's in, for the card's arrows.
    func showCard(_ book: Book, among books: [Book], from link: UUID) {
        let row = books.contains { $0.id == book.id } ? books : [book]
        withAnimation(.smooth(duration: 0.45)) {
            card = Card(books: row, index: row.firstIndex { $0.id == book.id } ?? 0, heroLink: link)
        }
        Task {
            try? await Task.sleep(for: .seconds(0.5))
            if card?.heroLink == link { card?.landed = true }
        }
    }

    func stepCard(by step: Int) {
        guard let current = card, current.books.indices.contains(current.index + step) else { return }
        // The direction first, so the outgoing card's transition already knows which way to go.
        card?.forward = step > 0
        Task {
            guard var next = card, next.books.indices.contains(next.index + step) else { return }
            next.index += step
            next.heroLink = nil
            withAnimation(.smooth(duration: 0.35)) { card = next }
        }
    }

    func closeCard() {
        guard let current = card, !current.closing else { return }
        // The flying cover takes over from the card's, then flies home while the card shrinks; only then does it go,
        // so it and the tile are never both the cover's source.
        card?.landed = false
        Task {
            withAnimation(.smooth(duration: 0.4)) { card?.closing = true }
            try? await Task.sleep(for: .seconds(0.45))
            if card?.closing == true { card = nil }
        }
    }

    func closeReader() {
        slideWindow(opening: false)
        readerBook = nil
    }

    /// Pushes the window's picture sideways as the content swaps: the reader comes in from the right, and goes out
    /// to the right. A Core Animation transition, because SwiftUI's don't move the AppKit views inside.
    private func slideWindow(opening: Bool) {
        #if os(macOS)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let view = NSApp.keyWindow?.contentView else { return }
        view.wantsLayer = true
        let push = CATransition()
        push.type = .push
        push.subtype = opening ? .fromRight : .fromLeft
        push.duration = 0.3
        push.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer?.add(push, forKey: "readerSlide")
        #endif
    }
}

extension View {
    /// Where a tab's navigation stack can go: a book, a series or author, or a library collection.
    func bookDestinations() -> some View {
        navigationDestination(for: Book.self) { BookDetailView(book: $0) }
            .navigationDestination(for: BookCollection.self) { CollectionView(collection: $0) }
            .navigationDestination(for: LibraryFilter.self) { filter in
                LibraryContent(filter: filter, title: filter.title)
            }
    }

    /// The account button at the top of Home and Library on iPhone; the sidebar has it at the bottom.
    func accountToolbar() -> some View { modifier(AccountToolbar()) }
}

private struct AccountToolbar: ViewModifier {
    @Environment(\.pageCovered) private var covered
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content.toolbar {
            if !covered, sizeClass != .regular { ToolbarItem(placement: .primaryAction) { AccountButton() } }
        }
    }
}

/// The signed-in account's initials (or a person), opening accounts and settings.
struct AccountButton: View {
    /// With the account's name beside the initials, as at the bottom of the sidebar.
    var showsName = false
    @Environment(AppActions.self) private var actions
    @Query(sort: \Account.createdAt) private var accounts: [Account]

    var body: some View {
        Button {
            actions.isShowingAccounts = true
        } label: {
            HStack(spacing: 10) {
                if let name {
                    Text(String(name.prefix(2)).uppercased())
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Color.accentColor.gradient, in: .circle)
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(showsName ? .title2 : nil)
                }
                if showsName {
                    Text(name ?? "Accounts & Settings")
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PlainInSidebar(isOn: showsName))  // The toolbar keeps its own style on iPhone.
        .accessibilityLabel("Accounts")
    }

    private var name: String? {
        guard let account = accounts.first(where: { $0.kind == .grimmory }) else { return nil }
        return account.username ?? account.displayName
    }
}

private struct PlainInSidebar: PrimitiveButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        if isOn {
            Button(configuration).buttonStyle(.plain)
        } else {
            Button(configuration).buttonStyle(.automatic)
        }
    }
}

#Preview {
    RootView()
        .previewEnvironment()
}

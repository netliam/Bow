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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query(sort: \Shelf.name) private var shelves: [Shelf]

    @State private var tab: Tab = .home
    #if os(macOS)
    @State private var stacks = PageStacks<Tab>()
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
        .environment(stack)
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
    /// The book open in the reader on a Mac, where the reader replaces the window's content.
    private(set) var readerBook: Book?

    func openReader(_ book: Book) {
        slideWindow(opening: true)
        readerBook = book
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

    /// The account button at the top of Home and Library.
    func accountToolbar() -> some View { modifier(AccountToolbar()) }
}

private struct AccountToolbar: ViewModifier {
    @Environment(\.pageCovered) private var covered

    func body(content: Content) -> some View {
        content.toolbar {
            if !covered { ToolbarItem(placement: .primaryAction) { AccountButton() } }
        }
    }
}

/// The signed-in account's initials (or a person), opening accounts and settings.
struct AccountButton: View {
    @Environment(AppActions.self) private var actions
    @Query(sort: \Account.createdAt) private var accounts: [Account]

    var body: some View {
        Button {
            actions.isShowingAccounts = true
        } label: {
            if let initials {
                Text(initials)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.accentColor.gradient, in: .circle)
            } else {
                Image(systemName: "person.crop.circle")
            }
        }
        .accessibilityLabel("Accounts")
    }

    private var initials: String? {
        guard let account = accounts.first(where: { $0.kind == .grimmory }) else { return nil }
        let name = account.username ?? account.displayName
        return String(name.prefix(2)).uppercased()
    }
}

#Preview {
    RootView()
        .previewEnvironment()
}

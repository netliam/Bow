import BowLibrary
import BowModel
import BowSync
import GrimmoryAPI
import SwiftData
import SwiftUI

/// A book's page: read or download it, set its read status and rating (synced to Grimmory), and see what the
/// server knows about it. Works offline with what's stored; the description and publisher details load live.
struct BookDetailView: View {
    let book: Book
    /// Laid out as the Mac's book card (`BookCardOverlay`) rather than a page.
    var isCard = false
    /// In the card, the cover is hidden while the flying one (`BookCardOverlay`) stands in for it.
    var hidesCover = false

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(LibrarySync.self) private var librarySync
    @Environment(DownloadCenter.self) private var downloads
    @Environment(LocalImporter.self) private var importer
    @Environment(AppActions.self) private var actions
    @Environment(AudioPlayer.self) private var audio
    @State private var detail: GrimmoryBookDetail?
    @State private var readerBook: Book?
    @State private var openWhenDownloaded = false
    @State private var isConfirmingDelete = false
    @State private var tint: Color?
    @State private var showsFullDescription = false

    var body: some View {
        Group {
            if isCard { card } else { page }
        }
        .task(id: book.remoteID) { await loadDetail() }
        .onChange(of: file?.downloadState) { _, state in
            if state == .downloaded, openWhenDownloaded {
                openWhenDownloaded = false
                read()
            }
        }
        .confirmationDialog("Delete \(book.title) from this device?", isPresented: $isConfirmingDelete,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteLocalBook() }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                readButton
                if let fraction = book.progress?.fraction, fraction > 0 {
                    HStack(spacing: 8) {
                        ProgressRing(fraction: fraction)
                            .frame(width: 22, height: 22)
                        Text("\(Int((min(fraction, 1) * 100).rounded()))% read")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                statusAndRating
                about
            }
            .padding()
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(book.title)
        .inlineNavigationTitle()
        .toolbar { toolbarMenu }
        #if os(iOS)
        .fullScreenCover(item: $readerBook) { ReaderScreen(book: $0) }
        #endif
    }

    private var file: BookFile? { book.readableFile }
    private var isLocal: Bool { book.account?.kind == .local }
    /// Has a place in the book on this device: a CFI (EPUB) or a page (PDF).
    private var hasStarted: Bool { book.progress?.cfi != nil || book.progress?.spineIndex != nil }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            CoverView(book: book)
                .frame(width: 140)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.title)
                    .font(.title2.bold())
                if let subtitle = detail?.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.headline).foregroundStyle(.secondary)
                }
                ForEach(book.authors, id: \.self) { author in
                    PageLink(value: BookCollection.author(author)) {
                        Text(author)
                            .font(.body)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)  // Plain tinted text on Mac too, where links otherwise draw as buttons.
                    .foregroundStyle(.tint)
                    .accessibilityHint("Shows this author's books.")
                }
                if let series = book.seriesName {
                    PageLink(value: BookCollection.series(series)) {
                        Text(book.seriesNumber.map { "Book \($0.formatted()) of \(series)" } ?? series)
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .accessibilityHint("Shows the series.")
                }
            }
        }
    }

    @ViewBuilder private var readButton: some View {
        if let file {
            switch file.downloadState {
            case .downloaded:
                Button { read() } label: {
                    Label(book.isAudiobook ? (hasStarted ? "Continue Listening" : "Listen") : (hasStarted ? "Continue Reading" : "Read"),
                          systemImage: book.isAudiobook ? "headphones" : "book")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            case .downloading:
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: downloads.progress[file.id] ?? 0) { Text("Downloading…") }
                    Button("Cancel", role: .cancel) { downloads.cancel(file) }
                }
            case .remote, .failed:
                VStack(alignment: .leading, spacing: 8) {
                    if book.isAudiobook {
                        // Audiobooks stream; downloading is for offline.
                        Button { read() } label: {
                            Label(hasStarted ? "Continue Listening" : "Listen", systemImage: "headphones")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Button("Download for Offline", systemImage: "icloud.and.arrow.down") { downloads.download(file) }
                    } else {
                        Button {
                            openWhenDownloaded = true
                            downloads.download(file)
                        } label: {
                            Label("Download and Read", systemImage: "icloud.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    if let failure = downloads.failures[file.id] {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
        } else {
            Label("Bow opens EPUB and PDF books and audiobooks for now. Comic support is coming.", systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var statusAndRating: some View {
        statusRows
            .padding()
            .background(.background.secondary, in: .rect(cornerRadius: 12))
    }

    private var statusRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusPicker(book: book)

            shelvesRow

            HStack(spacing: 4) {
                Text("Rating").foregroundStyle(.secondary)
                Spacer()
                ForEach(1...5, id: \.self) { star in
                    Button {
                        setRating(book.rating == star ? nil : star)  // Tapping the current rating clears it.
                    } label: {
                        Image(systemName: star <= (book.rating ?? 0) ? "star.fill" : "star")
                            .foregroundStyle(.yellow)
                            .imageScale(.large)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                }
            }
        }
    }

    /// The account's regular shelves, to put the book on or take it off. Magic shelves are filters, so they're
    /// listed but can't be toggled.
    @ViewBuilder private var shelvesRow: some View {
        let all = allShelves
        let regular = all.filter { $0.kind == .regular }
        if !isLocal, !all.isEmpty {
            HStack {
                Text("Shelves").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    shelfMenuItems
                } label: {
                    Text(shelfSummary(regular))
                        .lineLimit(1)
                }
                #if os(iOS)
                .menuActionDismissBehavior(.disabled)
                #endif
            }
        }
    }

    private var allShelves: [Shelf] {
        (book.account?.shelves ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @ViewBuilder private var shelfMenuItems: some View {
        ForEach(allShelves.filter { $0.kind == .regular }) { shelf in
            Toggle(isOn: shelfBinding(shelf)) {
                Label(shelf.name, systemImage: ShelfIcon.symbol(for: shelf))
            }
        }
        let magic = allShelves.filter { $0.kind == .magic && $0.books.contains { $0.id == book.id } }
        if !magic.isEmpty {
            Section("Magic Shelves") {
                ForEach(magic) { shelf in
                    Label(shelf.name, systemImage: ShelfIcon.symbol(for: shelf))
                }
            }
        }
    }

    private func shelfSummary(_ regular: [Shelf]) -> String {
        let names = regular.filter { shelf in book.shelves.contains { $0.id == shelf.id } }.map(\.name)
        return names.isEmpty ? "None" : names.formatted(.list(type: .and))
    }

    private func shelfBinding(_ shelf: Shelf) -> Binding<Bool> {
        Binding {
            book.shelves.contains { $0.id == shelf.id }
        } set: { isOn in
            ShelfOutbox.set(book, on: shelf, isOn, in: modelContext)
            try? modelContext.save()
            Task { await librarySync.pushChanges(modelContext.container) }
        }
    }

    @ViewBuilder private var about: some View {
        if let detail {
            VStack(alignment: .leading, spacing: 12) {
                if let description = detail.description.map(Self.plainText), !description.isEmpty {
                    Text(description)
                        .font(.body)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    row("Publisher", detail.publisher)
                    row("Published", detail.publishedDate)
                    row("Pages", detail.pageCount.map(String.init))
                    row("Language", detail.language)
                    row("Library", detail.libraryName)
                    row("Categories", detail.categories.isEmpty ? nil : detail.categories.joined(separator: ", "))
                }
                .font(.subheadline)
            }
        }
    }

    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value)
            }
        }
    }

    @ToolbarContentBuilder private var toolbarMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu("More", systemImage: "ellipsis.circle") {
                if isLocal {
                    Button("Delete from Library", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                } else if let file, file.downloadState == .downloaded {
                    Button("Remove Download", systemImage: "trash") { downloads.removeDownload(file) }
                }
            }
        }
    }

    // MARK: Card

    private var card: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                cardHeader
                    .padding(.horizontal, 40)
                    .padding(.top, 72)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tint ?? Color(white: 0.35))
                    .environment(\.colorScheme, .dark)  // The tint is dark enough for white text.
                cardAbout
                    .padding(40)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.groupedBackground)
        .overlay(alignment: .top) { cardBar }
        .animation(.easeInOut(duration: 0.3), value: tint)
    }

    private var cardBar: some View {
        HStack {
            Button("Close", systemImage: "xmark") { actions.closeCard() }
                .buttonBorderShape(.circle)
            Spacer()
            if !allShelves.isEmpty {
                Menu("Shelves", systemImage: "plus") { shelfMenuItems }
                    .menuIndicator(.hidden)
            }
            if let file, file.downloadState == .downloaded {
                Menu("More", systemImage: "ellipsis") {
                    Button("Remove Download", systemImage: "trash") { downloads.removeDownload(file) }
                }
                .menuIndicator(.hidden)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .controlSize(.large)
        .padding(14)
        .environment(\.colorScheme, .dark)
    }

    private var cardHeader: some View {
        HStack(alignment: .top, spacing: 32) {
            CoverView(book: book)
                .frame(width: 175)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                .opacity(hidesCover ? 0 : 1)
                .anchorPreference(key: CardCoverSlot.self, value: .bounds) { $0 }
            VStack(alignment: .leading, spacing: 6) {
                if let series = book.seriesName {
                    cardLink(.series(series)) {
                        Text((book.seriesNumber.map { "Book \($0.formatted()), " } ?? "") + series)
                            .font(.caption.weight(.semibold))
                            .textCase(.uppercase)
                            .kerning(0.6)
                            .underline()
                    }
                    .padding(.bottom, 6)
                }
                Text(book.title)
                    .font(.system(.title, design: .serif).weight(.semibold))
                if let subtitle = detail?.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.system(.title3, design: .serif)).foregroundStyle(.secondary)
                }
                ForEach(book.authors, id: \.self) { author in
                    cardLink(.author(author)) {
                        HStack(spacing: 3) {
                            Text(author)
                            Image(systemName: "chevron.forward").font(.caption.weight(.bold))
                        }
                        .font(.subheadline)
                    }
                }
                let meta = [book.rating.map { "★ \($0)" }, detail?.categories.first].compactMap { $0 }
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                cardReadBox.padding(.top, 14)
                statusRows
                    .padding(16)
                    .background(.white.opacity(0.12), in: .rect(cornerRadius: 14))
            }
            .foregroundStyle(.white)
        }
    }

    private var readFraction: Double? { book.progress.map(\.fraction).flatMap { $0 > 0 ? $0 : nil } }

    private var cardReadBox: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(file?.format == .audiobook ? "Audiobook" : file?.format.rawValue.uppercased() ?? "Book")
                    .font(.headline)
                let facts = [detail?.publishedDate.map { String($0.prefix(4)) },
                             detail?.pageCount.map { "\($0) Pages" },
                             readFraction.map { "\(Int((min($0, 1) * 100).rounded()))% read" }]
                    .compactMap { $0 }
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            cardReadButton
        }
        .padding(16)
        .background(.white.opacity(0.12), in: .rect(cornerRadius: 14))
    }

    @ViewBuilder private var cardReadButton: some View {
        if let file {
            switch file.downloadState {
            case .downloaded:
                Button(hasStarted ? "Continue" : book.isAudiobook ? "Listen" : "Read") { read() }
                    .buttonStyle(CardButtonStyle())
            case .downloading:
                HStack {
                    ProgressView(value: downloads.progress[file.id] ?? 0).frame(width: 90)
                    Button("Cancel", systemImage: "xmark.circle.fill") { downloads.cancel(file) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
            case .remote, .failed:
                VStack(alignment: .trailing, spacing: 6) {
                    if book.isAudiobook {
                        Button(hasStarted ? "Continue" : "Listen") { read() }
                            .buttonStyle(CardButtonStyle())
                        Button("Download for Offline") { downloads.download(file) }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                    } else {
                        Button("Download") {
                            openWhenDownloaded = true
                            downloads.download(file)
                        }
                        .buttonStyle(CardButtonStyle())
                    }
                    if let failure = downloads.failures[file.id] {
                        Label(failure, systemImage: "exclamationmark.triangle").font(.caption)
                    }
                }
            }
        } else {
            Text("Comics are coming").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var cardAbout: some View {
        if let detail {
            VStack(alignment: .leading, spacing: 28) {
                if let description = detail.description.map(Self.plainText), !description.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Description").font(.system(.title3, design: .serif).weight(.semibold))
                        Text(description)
                            .lineLimit(showsFullDescription ? nil : 5)
                        if !showsFullDescription, description.count > 400 {
                            Button("More") { withAnimation { showsFullDescription = true } }
                                .buttonStyle(.plain)
                                .foregroundStyle(.tint)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Details").font(.system(.title3, design: .serif).weight(.semibold))
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        row("Publisher", detail.publisher)
                        row("Published", detail.publishedDate)
                        row("Pages", detail.pageCount.map(String.init))
                        row("Language", detail.language)
                        row("Library", detail.libraryName)
                        row("Categories", detail.categories.isEmpty ? nil : detail.categories.joined(separator: ", "))
                    }
                    .font(.subheadline)
                }
            }
        } else if book.remoteID != nil {
            // A symbol, not `ProgressView`: AppKit's spinner logs layout warnings while the card scales and slides.
            Image(systemName: "progress.indicator")
                .font(.title2)
                .foregroundStyle(.secondary)
                .symbolEffect(.variableColor.iterative)
                .frame(maxWidth: .infinity)
        }
    }

    /// An author or series link in the card: opens its page on the tab underneath, closing the card.
    private func cardLink<Label: View>(_ collection: BookCollection, @ViewBuilder label: () -> Label) -> some View {
        PageLink(value: collection, label: label)
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { actions.closeCard() })
    }

    // MARK: Actions

    /// Opens the reader over the whole screen (on a Mac, in place of the window's content).
    private func read() {
        if book.isAudiobook {
            actions.closeCard()
            Task { await audio.play(book) }
            return
        }
        #if os(macOS)
        actions.openReader(book)
        #else
        readerBook = book
        #endif
    }

    private func setRating(_ rating: Int?) {
        book.rating = rating
        queue(.rating)
    }

    private func queue(_ kind: BookOutbox.Kind) {
        librarySync.queue(kind, for: book, in: modelContext)
    }

    private func loadDetail() async {
        if isCard, let image = await CoverView.image(for: book) { tint = image.readableTint() }
        guard let remoteID = book.remoteID, let account = book.account,
              let client = GrimmoryAccounts.client(for: account)
        else { return }
        detail = try? await client.bookDetail(bookID: remoteID)
    }

    private func deleteLocalBook() {
        importer.delete(book)
        dismiss()
    }

    /// Grimmory descriptions are often HTML from metadata providers; show them as plain paragraphs.
    static func plainText(_ html: String) -> String {
        var text = html
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</p>", with: "\n\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, character) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The card's white Read and Download capsule.
private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.black)
            .frame(minWidth: 100)
            .padding(.vertical, 7)
            .padding(.horizontal, 14)
            .background(.white.opacity(configuration.isPressed ? 0.75 : 1), in: .capsule)
            .contentShape(.capsule)
    }
}

#Preview("Reading") {
    NavigationStack { BookDetailView(book: PreviewData.shared.books[0]) }
        .previewEnvironment()
}

#Preview("Not downloaded") {
    NavigationStack { BookDetailView(book: PreviewData.shared.books[1]) }
        .previewEnvironment()
}

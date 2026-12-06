import BookKit
import SwiftUI

/// Which of the Mac reader's popovers is open. The reader's `presentPanel` sets these too, so its own shortcuts
/// (⌘F for search) open the popovers instead of full-window sheets.
@Observable
final class MacReaderPanels {
    var contents = false
    var bookmarks = false
    var highlights = false
    var search = false
    var themes = false
    var customizing = false
    /// Toolbar buttons show after a click and fade after a pause, leaving the page, title, page numbers and arrows.
    var chromeVisible = true
    private var hideTask: Task<Void, Never>?

    private var isPanelOpen: Bool { contents || bookmarks || highlights || search || themes || customizing }

    func revealChrome() {
        withAnimation(.easeInOut(duration: 0.3)) { chromeVisible = true }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            if isPanelOpen { revealChrome() } else { withAnimation(.easeInOut(duration: 0.3)) { chromeVisible = false } }
        }
    }

    /// For `BKReaderConfiguration.presentPanel` and the PDF builder: the panels Bow shows as popovers.
    func present(_ panel: BKReaderPanel) -> Bool {
        revealChrome()  // The popovers hang off toolbar buttons, which must exist.
        switch panel {
        case .contents: contents = true
        case .bookmarks: bookmarks = true
        case .highlights: highlights = true
        case .search: search = true
        case .settings: themes = true
        default: return false
        }
        return true
    }
}

struct MacReaderLayout: ViewModifier {
    @ObservedObject var controller: BKReaderController
    @Bindable var panels: MacReaderPanels
    /// EPUBs have themes and text size; PDFs don't.
    let hasSettings: Bool
    /// The open EPUB, for the Customize Theme preview's text.
    var epub: BKEpubBook?
    /// The chapter the reader is in, for the preview to start at the current page.
    var spineIndex: Int?
    let onClose: () -> Void
    static let margin: CGFloat = 38
    static let textInset: CGFloat = 24
    static let toolbarHeight: CGFloat = 52
    /// Room under the text for the page numbers (BookKit keeps a little more above them).
    static let footerHeight: CGFloat = 24

    /// Drawn on the page rather than in the toolbar, so it stays when the toolbar hides.
    private var title: some View {
        Text(controller.title)
            .font(.headline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 200)  // Clear of the toolbar buttons.
            .frame(height: Self.toolbarHeight)
            .allowsHitTesting(false)
    }

    private var spot: ThemePreviewBook.Spot? {
        guard let spineIndex else { return nil }
        let pages = controller.visiblePages
        let fraction = pages.flatMap { pages in
            pages.chapter.flatMap { range in
                pages.chapterTotal.map { Double(range.lowerBound - 1) / Double(max($0, 1)) }
            }
        }
        return ThemePreviewBook.Spot(spineIndex: spineIndex, fraction: fraction ?? 0)
    }

    func body(content: Content) -> some View {
        let page = hasSettings ? controller.preview(of: controller.theme) : nil
        let ink = page?.text ?? .primary
        content
            .simultaneousGesture(TapGesture().onEnded { panels.revealChrome() })
            .task { panels.revealChrome() }
            .padding(.horizontal, Self.margin)
            #if os(macOS)
            // A fixed top, so hiding the toolbar doesn't change the page size and repaginate.
            .padding(.top, Self.toolbarHeight)
            .padding(.bottom, Self.footerHeight)
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) { title.ignoresSafeArea(.container, edges: .top) }
            #endif
            .background((page?.background ?? Color.pageBackground).ignoresSafeArea())
            .overlay(alignment: .leading) { arrow(forward: false, ink: ink) }
            .overlay(alignment: .trailing) { arrow(forward: true, ink: ink) }
            .overlay(alignment: .bottom) { footer(ink: ink) }
            .toolbar { toolbar }
            .sheet(isPresented: $panels.customizing) { CustomizeThemeSheet(controller: controller, epub: epub, start: spot) }
            .toolbarRole(.editor)
            .toolbar(removing: .title)
            #if os(macOS)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbarVisibility(panels.chromeVisible ? .visible : .hidden, for: .windowToolbar)
            #endif
            #if os(iOS)
            .toolbarVisibility(.visible, for: .navigationBar)  // BookKit's view hides the bar for its own controls.
            #endif
            .inlineNavigationTitle()
            .background { shortcuts }
    }

    private func arrow(forward: Bool, ink: Color) -> some View {
        Button {
            forward ? controller.nextPage() : controller.previousPage()
        } label: {
            Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                .font(.system(size: 26, weight: .medium))
                .scaleEffect(x: 0.6, y: 1.35)  // Tall and narrow.
        }
        .buttonStyle(PageArrowButtonStyle(ink: ink))
        .disabled(forward ? controller.isAtEnd : controller.isAtStart)
        .accessibilityLabel(forward ? "Next Page" : "Previous Page")
        .frame(width: Self.margin + Self.textInset)  // Centred between the window's edge and the text.
    }

    private func footer(ink: Color) -> some View {
        let pages = controller.visiblePages
        // One baseline for the page numbers and the pages left, so they read as one line.
        return ZStack(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
            // Until the whole book is counted (it takes a while on a long one), the pages of the chapter.
            if let range = pages?.book ?? pages?.chapter, let total = pages?.bookTotal ?? pages?.chapterTotal {
                let suffix = pages?.book == nil ? " in chapter" : ""
                HStack(spacing: 0) {
                    ForEach(Array(range), id: \.self) { number in
                        // While reading, just the number; with the toolbar showing, the total too.
                        Text(panels.chromeVisible ? "\(number) of \(total)\(suffix)" : "\(number)")
                            .frame(maxWidth: .infinity)
                    }
                }
                .font(.footnote.weight(.medium).monospacedDigit())
            }
            // Only with the toolbar, like the totals: hidden while reading.
            if panels.chromeVisible, let left = pages?.pagesLeftInChapter, left > 0 {
                Text(left == 1 ? "1 page left in chapter" : "\(left) pages left in chapter")
                    .font(.caption.weight(.medium))
            }
        }
        .foregroundStyle(ink.opacity(0.55))
        .padding(.horizontal, Self.margin)
        .padding(.bottom, 22)
        .allowsHitTesting(false)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Back", systemImage: "chevron.backward", action: onClose)
        }
        ToolbarItemGroup(placement: .navigation) {
            Button("Contents", systemImage: "list.bullet") { panels.contents = true }
                .popover(isPresented: $panels.contents) {
                    BKReaderPanelView(.contents, controller: controller) { panels.contents = false }
                        .frame(width: 360, height: 520)
                }
            Button("Bookmarks", systemImage: "bookmark.square") { panels.bookmarks = true }
                .popover(isPresented: $panels.bookmarks) {
                    BKReaderPanelView(.bookmarks, controller: controller) { panels.bookmarks = false }
                        .frame(width: 360, height: 520)
                }
            Button("Highlights", systemImage: "highlighter") { panels.highlights = true }
                .popover(isPresented: $panels.highlights) {
                    BKReaderPanelView(.highlights, controller: controller) { panels.highlights = false }
                        .frame(width: 360, height: 520)
                }
        }
        #if os(iOS)
        ToolbarItem(placement: .secondaryAction) {
            Text(controller.title)
                .font(.headline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .sharedBackgroundVisibility(.hidden)
        #else
        ToolbarSpacer(.flexible)  // Without the title item, the group below would sit next to Contents.
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            if hasSettings {
                Button("Themes & Settings", systemImage: "textformat.size") { panels.themes = true }
                    .popover(isPresented: $panels.themes) { ThemesPopover(controller: controller) { panels.customizing = true } }
            }
            Button("Search", systemImage: "magnifyingglass") { panels.search = true }
                .popover(isPresented: $panels.search) {
                    // No height: it fits the field and recent searches, and grows for results.
                    BKReaderPanelView(.search(""), controller: controller) { panels.search = false }
                        .frame(width: 380)
                }
            
            Button(controller.isCurrentPageBookmarked ? "Remove Bookmark" : "Add Bookmark",
                   systemImage: controller.isCurrentPageBookmarked ? "bookmark.fill" : "bookmark") {
                controller.toggleBookmark()
            }
        }
    }

    private var shortcuts: some View {
        Group {
            Button("Add Bookmark") { controller.toggleBookmark() }
                .keyboardShortcut("d")
            if hasSettings {
                Button("Larger Text") { step(textSize: 1) }
                    .keyboardShortcut("+")
                Button("Larger Text") { step(textSize: 1) }
                    .keyboardShortcut("=")
                Button("Smaller Text") { step(textSize: -1) }
                    .keyboardShortcut("-")
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func step(textSize change: Int) {
        let range = BKReaderController.textSizeRange
        controller.textSize = min(max(controller.textSize + change, range.lowerBound), range.upperBound)
    }
}

private struct ThemesPopover: View {
    @ObservedObject var controller: BKReaderController
    let onCustomize: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// Kept here: the controller doesn't publish this setting, so the label wouldn't follow the slider.
    @State private var swipeThreshold = 0.3
    @State private var showsSizeDots = false
    @State private var hideDots: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 14) {
            Text("Themes & Settings")
                .font(.headline)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 8) {
                    textSizeButtons
                    sizeDots
                }
                Button {
                    controller.followsSystemAppearance.toggle()
                } label: {
                    Image(systemName: "circle.lefthalf.filled")
                        .frame(width: 64, height: 36)
                        .background(controller.followsSystemAppearance ? AnyShapeStyle(.tint.opacity(0.35))
                                                                       : AnyShapeStyle(.quaternary), in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Match System Appearance")
                .accessibilityAddTraits(controller.followsSystemAppearance ? .isSelected : [])
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(BKReaderTheme.allCases, id: \.self, content: tile)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Swipe Resistance").font(.subheadline)
                HStack {
                    // BookKit allows 5% to 90%; 10% to 90% keeps the ends usable.
                    Slider(value: $swipeThreshold, in: 0.1...0.9, step: 0.05)
                    Text(swipeThreshold, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Button {
                dismiss()
                onCustomize()
            } label: {
                Label("Customize", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(.quaternary, in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { swipeThreshold = controller.swipeTurnThreshold }
        .onChange(of: controller.textSize) {
            hideDots?.cancel()
            showsSizeDots = true
            hideDots = Task {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { showsSizeDots = false }
            }
        }
        .onChange(of: swipeThreshold) { controller.swipeTurnThreshold = swipeThreshold }
    }

    /// One dot per text size, up to the current one filled; shown for a moment after the size changes.
    private var sizeDots: some View {
        HStack(spacing: 0) {
            ForEach(Array(BKReaderController.textSizeRange), id: \.self) { step in
                Circle()
                    .fill(step <= controller.textSize ? Color.primary : Color.primary.opacity(0.2))
                    .frame(width: 6, height: 6)
                    .frame(maxWidth: .infinity)
            }
        }
        .opacity(showsSizeDots ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: showsSizeDots)
        .animation(.easeInOut(duration: 0.2), value: controller.textSize)
        .accessibilityHidden(true)
    }

    private var textSizeButtons: some View {
        let range = BKReaderController.textSizeRange
        return HStack(spacing: 0) {
            Button {
                controller.textSize = max(controller.textSize - 1, range.lowerBound)
            } label: {
                Text("A").font(.system(size: 13)).frame(maxWidth: .infinity, minHeight: 36).contentShape(.rect)
            }
            .disabled(controller.textSize <= range.lowerBound)
            .accessibilityLabel("Smaller Text")
            Divider().frame(height: 20)
            Button {
                controller.textSize = min(controller.textSize + 1, range.upperBound)
            } label: {
                Text("A").font(.system(size: 20)).frame(maxWidth: .infinity, minHeight: 36).contentShape(.rect)
            }
            .disabled(controller.textSize >= range.upperBound)
            .accessibilityLabel("Larger Text")
        }
        .buttonStyle(.plain)
        .background(.quaternary, in: .capsule)
    }

    private func tile(_ theme: BKReaderTheme) -> some View {
        let preview = controller.preview(of: theme)
        let isSelected = controller.theme == theme
        return Button {
            controller.theme = theme
        } label: {
            VStack(spacing: 2) {
                Text("Aa").font(.system(size: 24, weight: preview.fontWeight, design: .serif))
                Text(theme.name).font(.caption.weight(preview.fontWeight))
            }
            .foregroundStyle(preview.text)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(preview.background, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                  lineWidth: isSelected ? 2.5 : 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CustomizeThemeSheet: View {
    @ObservedObject var controller: BKReaderController
    let epub: BKEpubBook?
    let start: ThemePreviewBook.Spot?
    @StateObject private var preview = BKReaderController()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Customize Theme").font(.headline)
                HStack {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
                // A sheet has no window toolbar, so its buttons get the toolbar's round glass only by hand.
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            }
            .padding()
            ThemePreview(controller: preview, epub: epub, start: start)
                .frame(height: 230)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
            Form {
                Section("Text") {
                    Picker("Font", systemImage: "textformat", selection: bind(\.font)) {
                        ForEach(controller.fonts) { Text($0.name).tag($0.id) }
                    }
                    Toggle("Bold Text", systemImage: "bold", isOn: Binding(
                        get: { controller.theme == .bold },
                        set: { value in both { $0.theme = value ? .bold : .original } }))
                }
                Section("Accessibility & Layout Options") {
                    layoutControls
                }
                Section {
                    Button("Reset Theme", role: .destructive, action: reset)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .contentShape(.rect)
                        .buttonStyle(.plain)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 680)
    }

    @ViewBuilder private var layoutControls: some View {
        Picker("Line Spacing", selection: layout(\.lineSpacing)) {
            ForEach(BKLineSpacing.allCases, id: \.self) { Text($0.name) }
        }
        Picker("Margins", selection: layout(\.margins)) {
            ForEach(BKPageMargins.allCases, id: \.self) { Text($0.name) }
        }
        Toggle("Justify Text", isOn: layout(\.justified))
        spacing("Character Spacing", value: layout(\.characterSpacing))
        spacing("Word Spacing", value: layout(\.wordSpacing))
    }
    

    private func spacing(_ title: LocalizedStringKey, value: Binding<Int>) -> some View {
        LabeledContent(title) {
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) }),
                   in: Double(BKTextLayout.spacingSteps.lowerBound)...Double(BKTextLayout.spacingSteps.upperBound),
                   step: 1)
                .frame(width: 240)
        }
    }

    private func both(_ change: (BKReaderController) -> Void) {
        change(controller)
        change(preview)
    }

    private func bind<V>(_ path: ReferenceWritableKeyPath<BKReaderController, V>) -> Binding<V> {
        Binding(get: { controller[keyPath: path] }, set: { value in both { $0[keyPath: path] = value } })
    }

    private func layout<V>(_ path: WritableKeyPath<BKTextLayout, V>) -> Binding<V> {
        Binding(get: { controller.textLayout[keyPath: path] },
                set: { value in both { $0.textLayout[keyPath: path] = value } })
    }

    private func reset() {
        both {
            $0.textLayout = BKTextLayout()
            $0.theme = .original
            if let first = $0.fonts.first { $0.font = first.id }
        }
    }
}

private struct PageArrowButtonStyle: ButtonStyle {
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        Arrow(configuration: configuration, ink: ink)
    }

    private struct Arrow: View {
        let configuration: Configuration
        let ink: Color
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            let isHighlighted = (isHovered || configuration.isPressed) && isEnabled
            configuration.label
                .frame(width: 28, height: 52)
                .background(ink.opacity(!isHighlighted ? 0 : (configuration.isPressed ? 0.22 : 0.12)), in: .capsule)
                .frame(width: 44, height: 84)
                .contentShape(.rect)
                .foregroundStyle(ink.opacity(!isEnabled ? 0.15 : (isHighlighted ? 0.85 : 0.5)))
                .animation(configuration.isPressed ? nil : .easeOut(duration: 0.25), value: configuration.isPressed)
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.15)) { isHovered = hovering }
                }
        }
    }
}

#Preview("Mac reader layout") {
    NavigationStack {
        Color.clear
            .modifier(MacReaderLayout(controller: BKReaderController(), panels: MacReaderPanels(), hasSettings: true,
                                      onClose: {}))
    }
}

#Preview("Themes & Settings") {
    ThemesPopover(controller: BKReaderController()) {}
}

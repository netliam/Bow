import BowModel
import SwiftUI

/// Opens a book: imported books go straight to the reader, since there's nothing more to show about them. Grimmory
/// books open their card over the window on a Mac (with `books` for its arrows), and their page elsewhere.
struct BookLink<Label: View>: View {
    let book: Book
    var books: [Book] = []
    @ViewBuilder let label: Label
    @Environment(AppActions.self) private var actions
    @Environment(AudioPlayer.self) private var audio
    @Environment(\.bookCardSpace) private var space
    /// This link's own id for the flying cover.
    @State private var linkID = UUID()

    var body: some View {
        if book.account?.kind == .local, book.readableFile != nil {
            Button {
                if book.isAudiobook { Task { await audio.play(book) } } else { actions.openReader(book) }
            } label: { label }
        } else {
            #if os(macOS)
            Button { actions.showCard(book, among: books, from: linkID) } label: {
                label.environment(\.coverHero, space.map {
                    CoverHero(space: $0, linkID: linkID, isAway: actions.card?.heroLink == linkID && actions.card?.closing != true)
                })
            }
            #else
            PageLink(value: book) { label }
            #endif
        }
    }
}

extension EnvironmentValues {
    /// Where book covers fly between their tiles and the Mac's book card.
    @Entry var bookCardSpace: Namespace.ID?
    /// Set on a book link's label, so its cover can fly into the card.
    @Entry var coverHero: CoverHero?
}

struct CoverHero {
    let space: Namespace.ID
    let linkID: UUID
    /// The cover is out in the card: the tile's copy hides and gives up the shared id.
    let isAway: Bool
}

/// Ties a tile's cover to the card's flying cover. Always applied, so the cover keeps its identity.
struct HeroMatch: ViewModifier {
    let hero: CoverHero?
    @Namespace private var unmatched

    func body(content: Content) -> some View {
        content
            .matchedGeometryEffect(id: hero.map { $0.isAway ? "away" : $0.linkID.uuidString } ?? "none",
                                   in: hero?.space ?? unmatched)
            .opacity(hero?.isAway == true ? 0 : 1)
    }
}

/// Moving between cards: the old one slides to where its neighbour peeks, then fades; the new one slides in from
/// the other side.
struct CardSlide: Transition {
    let forward: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .visualEffect { view, proxy in
                view.offset(x: -phase.value * (forward ? 1 : -1) * (proxy.size.width + BookCardOverlayGap.peek))
            }
            .animation(.easeOut(duration: 0.2).delay(phase == .didDisappear ? 0.3 : 0)) {
                $0.opacity(phase == .didDisappear ? 0 : 1)
            }
    }
}

enum BookCardOverlayGap {
    /// How far past the card's edge a neighbouring card sits.
    static let peek: CGFloat = 60
}

/// Where the card draws its cover, for the flying one to land on.
struct CardCoverSlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

#if os(macOS)
/// The book card over the blurred tab, with arrows to the books beside it in the row it was opened from. The cover
/// flies from its tile while the rest of the card grows from the centre.
struct BookCardOverlay: View {
    let card: AppActions.Card?
    let space: Namespace.ID
    @Environment(AppActions.self) private var actions
    /// The neighbouring card peeking in while the pointer is beside the card: -1 left, 1 right, 0 none.
    @State private var peek = 0
    @State private var cardFrame = CGRect.zero
    /// The card's cover slot, kept for the flight home after the card has gone.
    @State private var lastSlot = CGRect.zero

    var body: some View {
        // Separate `if`s, so the backdrop fades while the card grows: a transition only runs on the view inserted.
        ZStack {
            if let card, !card.closing {
                Rectangle()
                    .fill(.black.opacity(0.25))
                    .background(.thinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { actions.closeCard() }
                    .transition(.opacity)
            }
            if let card, !card.closing {
                HStack(spacing: 8) {
                    arrow(card, by: -1).zIndex(1)
                    ZStack {
                        neighbour(card, by: -1)
                        neighbour(card, by: 1)
                        ZStack {
                            BookDetailView(book: card.book, isCard: true, hidesCover: flying(card))
                                .clipShape(.rect(cornerRadius: 26))
                                .id(card.book.id)
                                .transition(CardSlide(forward: card.forward))
                        }
                        .shadow(color: .black.opacity(0.3), radius: 30, y: 10)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { cardFrame = $0 }
                    }
                    .frame(maxWidth: 730)
                    arrow(card, by: 1).zIndex(1)
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 8)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .coordinateSpace(.named(Self.space))
        .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
            var side = 0
            if case .active(let point) = phase, let card, cardFrame != .zero {
                side = point.x < cardFrame.minX ? -1 : point.x > cardFrame.maxX ? 1 : 0
                if !card.books.indices.contains(card.index + side) { side = 0 }
            }
            if side != peek { withAnimation(.easeOut(duration: 0.25)) { peek = side } }
        }
        .overlayPreferenceValue(CardCoverSlot.self) { slot in
            GeometryReader { proxy in
                let frame = slot.map { proxy[$0] } ?? lastSlot
                Color.clear.onChange(of: frame, initial: true) { if slot != nil { lastSlot = frame } }
                if let card, flying(card), frame != .zero {
                    // Closing, the tile is the source again and this cover flies to it.
                    CoverView(book: card.book)
                        .matchedGeometryEffect(id: card.heroLink?.uuidString ?? "", in: space, isSource: !card.closing)
                        .frame(width: frame.width, height: frame.height)
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            .allowsHitTesting(false)
        }
        .background {
            if card != nil {
                Group {
                    Button("Close") { actions.closeCard() }.keyboardShortcut(.cancelAction)
                    Button("Previous Book") { actions.stepCard(by: -1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Next Book") { actions.stepCard(by: 1) }.keyboardShortcut(.rightArrow, modifiers: [])
                }
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
    }

    private static let space = "bookCardOverlay"

    /// The next or previous book's card beside this one, slid and faded in while the pointer is on that side.
    @ViewBuilder private func neighbour(_ card: AppActions.Card, by step: Int) -> some View {
        if card.books.indices.contains(card.index + step) {
            let shown = peek == step
            BookDetailView(book: card.books[card.index + step], isCard: true)
                .id(card.books[card.index + step].id)
                .clipShape(.rect(cornerRadius: 26))
                .preference(key: CardCoverSlot.self, value: nil)  // Only the front card's cover is the slot.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .opacity(shown ? 1 : 0)
                .visualEffect { content, proxy in
                    content.offset(x: CGFloat(step) * (proxy.size.width + (shown ? BookCardOverlayGap.peek : BookCardOverlayGap.peek * 2)))
                }
        }
    }

    /// The cover is on its way between the tile and the card, drawn above both.
    private func flying(_ card: AppActions.Card) -> Bool { card.heroLink != nil && (!card.landed || card.closing) }

    private func arrow(_ card: AppActions.Card, by step: Int) -> some View {
        let target = card.index + step
        return Button {
            actions.stepCard(by: step)
        } label: {
            // The frame is in the label, so the whole strip takes the click, not just the thin chevron.
            Image(systemName: step < 0 ? "chevron.backward" : "chevron.forward")
                .font(.system(size: 26, weight: .medium))
                .scaleEffect(x: 0.6, y: 1.35)  // Tall and narrow, like the reader's page arrows.
                .frame(width: 44, height: 84)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.7))
        .accessibilityLabel(step < 0 ? "Previous Book" : "Next Book")
        .opacity(card.books.indices.contains(target) ? 1 : 0)
        .disabled(!card.books.indices.contains(target))
    }
}
#endif

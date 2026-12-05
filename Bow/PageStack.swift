import SwiftUI

/// A link to a page in the tab's stack. On iOS that is a `NavigationLink`. A Mac `NavigationStack` pushes and pops
/// with no transition, so on a Mac the tabs use `MacPageStack`, which slides its pages, and this pushes onto it.
/// Without a `PageStack` around (Search, previews) it is a plain `NavigationLink`.
struct PageLink<Value: Hashable, Label: View>: View {
    let value: Value
    let label: Label

    init(value: Value, @ViewBuilder label: () -> Label) {
        self.value = value
        self.label = label()
    }

    #if os(macOS)
    @Environment(PageStack.self) private var stack: PageStack?
    #endif

    var body: some View {
        #if os(macOS)
        if let stack {
            Button { stack.push(value) } label: { label }
                .buttonStyle(.plain)
        } else {
            NavigationLink(value: value) { label }
        }
        #else
        NavigationLink(value: value) { label }
        #endif
    }
}

extension EnvironmentValues {
    /// True for a tab's first page while another page is on top of it. It stays alive, so it keeps its scroll
    /// position and filters, but must leave the window's toolbar and title to the page above.
    @Entry var pageCovered = false
}

#if os(macOS)
/// The pages pushed on one tab, as the values the links carry.
@MainActor @Observable final class PageStack {
    enum Direction { case forward, back }

    private(set) var pages: [AnyHashable] = []
    private(set) var direction = Direction.forward

    func push(_ value: AnyHashable) { move(.forward) { self.pages.append(value) } }

    func pop() {
        guard !pages.isEmpty else { return }
        move(.back) { self.pages.removeLast() }
    }

    private func move(_ direction: Direction, _ change: @escaping @MainActor () -> Void) {
        // The page on its way out reads this to pick its side, so it has to be set a render before the change.
        self.direction = direction
        Task { withAnimation(.smooth(duration: 0.3)) { change() } }
    }
}

/// One `PageStack` per tab, kept by the window so they survive the reader replacing the tabs.
@MainActor final class PageStacks<Key: Hashable> {
    private var stacks: [Key: PageStack] = [:]

    subscript(key: Key) -> PageStack {
        if let stack = stacks[key] { return stack }
        let stack = PageStack()
        stacks[key] = stack
        return stack
    }
}

/// Shows the tab's first page with the top page of its stack over it, sliding: forward in from the right, back in
/// from the left. The page that was there leaves the other way.
struct MacPageStack<Root: View, Page: View>: View {
    let stack: PageStack
    let root: Root
    let page: (AnyHashable) -> Page

    init(stack: PageStack, @ViewBuilder root: () -> Root, @ViewBuilder page: @escaping (AnyHashable) -> Page) {
        self.stack = stack
        self.root = root()
        self.page = page
    }

    var body: some View {
        let forward = stack.direction == .forward
        let covered = !stack.pages.isEmpty
        ZStack {
            // Kept alive under the pages, so going back finds it as it was; it drifts left as the page covers it.
            root
                .environment(\.pageCovered, covered)
                .background(Color.groupedBackground)
                .visualEffect { [covered] view, proxy in view.offset(x: covered ? -proxy.size.width * 0.3 : 0) }
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
            if let top = stack.pages.last {
                page(top)
                    .id(stack.pages.count)
                    .background(Color.groupedBackground)  // Opaque, so the page it slides over isn't seen through.
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button("Back", systemImage: "chevron.backward") { stack.pop() }
                                .keyboardShortcut("[", modifiers: .command)
                        }
                    }
                    .navigationBarBackButtonHidden()
                    .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading),
                                            removal: .move(edge: forward ? .leading : .trailing)))
            }
        }
        .onExitCommand { stack.pop() }
    }
}
#endif

private struct RootTitle: ViewModifier {
    let title: String
    @Environment(\.pageCovered) private var covered
    func body(content: Content) -> some View { content.navigationTitle(covered ? "" : title) }
}

extension View {
    /// A tab's first-page title, left blank while a page covers it (see `pageCovered`).
    func rootTitle(_ title: String) -> some View { modifier(RootTitle(title: title)) }
}

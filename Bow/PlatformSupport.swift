import SwiftUI

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

extension PlatformImage {
    var bowCGImage: CGImage? {
        #if canImport(UIKit)
        cgImage
        #else
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }
}

extension Color {
    /// The secondary label colour, which SwiftUI has no name for.
    static var secondaryText: Color {
        #if canImport(UIKit)
        Color(uiColor: .secondaryLabel)
        #else
        Color(nsColor: .secondaryLabelColor)
        #endif
    }

    static var groupedBackground: Color {
        #if canImport(UIKit)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

/// A view representable that reads the same on iOS and macOS: implement `makeWebView` and `updateWebView`.
#if canImport(UIKit)
protocol ViewRepresentable: UIViewRepresentable {
    associatedtype WebView: UIView
    func makeWebView(context: Context) -> WebView
    func updateWebView(_ view: WebView, context: Context)
}
extension ViewRepresentable {
    func makeUIView(context: Context) -> WebView { makeWebView(context: context) }
    func updateUIView(_ view: WebView, context: Context) { updateWebView(view, context: context) }
}
#else
protocol ViewRepresentable: NSViewRepresentable {
    associatedtype WebView: NSView
    func makeWebView(context: Context) -> WebView
    func updateWebView(_ view: WebView, context: Context)
}
extension ViewRepresentable {
    func makeNSView(context: Context) -> WebView { makeWebView(context: context) }
    func updateNSView(_ view: WebView, context: Context) { updateWebView(view, context: context) }
}
#endif

extension View {
    /// An inline navigation title; macOS has only the one style.
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// For account names, URLs and emails: no capital letters, and the keyboard that fits. A Mac has neither.
    func plainTextInput(_ keyboard: PlainKeyboard = .default) -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
            .keyboardType(keyboard == .url ? .URL : keyboard == .email ? .emailAddress : .default)
        #else
        self
        #endif
    }
}

enum PlainKeyboard { case `default`, url, email }

extension Color {
    static var pageBackground: Color {
        #if canImport(UIKit)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .textBackgroundColor)
        #endif
    }
}

#if os(macOS)
let isMacApp = true
#else
let isMacApp = false
#endif

extension View {
    /// A list in a sheet has no height of its own, so a Mac's sheet collapses around it without one.
    func sheetSize() -> some View {
        #if os(macOS)
        frame(width: 460, height: 520)
        #else
        self
        #endif
    }
}

#if os(macOS)
/// A tab's first page fades in the first time it shows; a Mac tab switch has no transition of its own.
private struct PageAppear: ViewModifier {
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.smooth(duration: 0.3)) { shown = true } }
    }
}
#endif

extension View {
    func pageAppear() -> some View {
        #if os(macOS)
        modifier(PageAppear())
        #else
        self
        #endif
    }
}

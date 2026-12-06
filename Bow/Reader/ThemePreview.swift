import BookKit
import SwiftUI

/// A one-page book for the Customize Theme preview, so BookKit itself draws the sample and it always matches the reader.
enum ThemePreviewBook {
    /// Used when the open book has no paragraph to borrow.
    static let sample = [
        "Around the time of Low, and having moved to Berlin, he had a torrid affair, and they were quite an item for a while.",
        "Romy flew into a rage one night and threw David out in the street, because she said he was stealing her ideas.",
    ]

    /// Where the reader is: a chapter, and how far through it (0–1).
    struct Spot { let spineIndex: Int; let fraction: Double }

    /// The first two full paragraphs from `start` on (the reader's page), or else from the book's beginning, as plain
    /// text.
    /// shortcut: places the page by its share of the chapter's HTML, so it can land a paragraph or so off; reads at
    /// most a dozen chapters with a regex and drops the book's own styling. Falls back to `sample` when a book's
    /// opening is all images or fixed layout.
    static func paragraphs(of epub: BKEpubBook?, from start: Spot? = nil) -> [String] {
        guard let epub else { return sample }
        if let start {
            let found = paragraphs(of: epub, spineIndex: start.spineIndex, fraction: start.fraction)
            if !found.isEmpty { return found }
        }
        let found = paragraphs(of: epub, spineIndex: 0, fraction: 0)
        return found.isEmpty ? sample : found
    }

    private static func paragraphs(of epub: BKEpubBook, spineIndex: Int, fraction: Double) -> [String] {
        var found: [String] = []
        for index in epub.spine.indices.dropFirst(spineIndex).prefix(12) where !epub.isFixedLayout(spineIndex: index) {
            guard let url = epub.chapterURL(forSpineIndex: index), let html = try? String(contentsOf: url, encoding: .utf8),
                  let paragraph = try? Regex(#"<p\b[^>]*>(.*?)</p>"#).dotMatchesNewlines()
            else { continue }
            // Only the first chapter starts part-way, at the page.
            let skip = index == spineIndex ? Int(Double(html.count) * min(max(fraction, 0), 1)) : 0
            let startIndex = html.index(html.startIndex, offsetBy: skip)
            for match in html[startIndex...].matches(of: paragraph) {
                let text = plain(String(html[match.range]))
                if text.count >= 150 { found.append(String(text.prefix(600))) }
                if found.count == 2 { return found }
            }
        }
        return found
    }

    private static func plain(_ html: String) -> String {
        var text = html.replacing(/<[^>]+>/, with: "")
        for (entity, character) in ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacing(/&#(x?)([0-9a-fA-F]+);/) { match in
            let scalar = UInt32(match.2, radix: match.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init)
            return scalar.map { String(Character($0)) } ?? ""
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Written to a temporary folder (BookKit parses an unzipped EPUB).
    static func book(from epub: BKEpubBook?, at start: Spot?) -> BKEpubBook? {
        let body = paragraphs(of: epub, from: start).map {
            "<p>\($0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))</p>"
        }.joined()
        let root = FileManager.default.temporaryDirectory.appending(path: "bow-theme-preview", directoryHint: .isDirectory)
        let files: [String: String] = [
            "META-INF/container.xml": """
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """,
            "content.opf": """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">bow-theme-preview</dc:identifier>
            <dc:title>Preview</dc:title><dc:language>en</dc:language></metadata>
            <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="page" href="page.xhtml" media-type="application/xhtml+xml"/></manifest>
            <spine><itemref idref="page"/></spine></package>
            """,
            "nav.xhtml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Preview</title></head>
            <body><nav epub:type="toc"><ol><li><a href="page.xhtml">Preview</a></li></ol></nav></body></html>
            """,
            "page.xhtml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Preview</title></head>
            <body>\(body)</body></html>
            """,
        ]
        do {
            try? FileManager.default.removeItem(at: root)
            for (path, content) in files {
                let url = root.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: url, atomically: true, encoding: .utf8)
            }
            return try BKEpubParser.parse(from: root)
        } catch {
            return nil
        }
    }
}

/// BookKit's own reader on the sample page. It shares the reader's saved settings, but doesn't hear changes made
/// through another controller, so the sheet applies each change to this one too.
struct ThemePreview: View {
    let controller: BKReaderController
    private let reader: BKReaderView?

    /// `epub` is the book that's open: its first full paragraphs from `start` are the sample text.
    init(controller: BKReaderController, epub: BKEpubBook?, start: ThemePreviewBook.Spot?) {
        self.controller = controller
        if let book = ThemePreviewBook.book(from: epub, at: start) {
            var configuration = BKReaderConfiguration()
            configuration.bookId = "theme-preview"
            configuration.defaults = UserDefaults(suiteName: "app.bow.reader") ?? .standard
            configuration.controls = []
            configuration.allowsPageCurl = false
            configuration.controller = controller
            reader = BKReaderViewBuilder.build(book, spineIndex: 0, delegate: nil, configuration: configuration)
        } else {
            reader = nil
        }
    }

    var body: some View {
        reader.allowsHitTesting(false)
    }
}

import BowModel
import Foundation
import ZIPFoundation

/// Where book files live on disk: `<root>/<book id>/book.<ext>`, with EPUBs unzipped next to it in `epub/` for
/// the reader. Paths stored in SwiftData are relative to `root`, so the app container can move between installs.
///
/// The root is excluded from iCloud backup: downloaded books can always be fetched from the server again.
public struct BookStorage: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `Application Support/Books`.
    public static let standard = BookStorage(root: .applicationSupportDirectory.appending(path: "Books", directoryHint: .isDirectory))

    public func directory(for bookID: UUID) -> URL {
        root.appending(path: bookID.uuidString, directoryHint: .isDirectory)
    }

    public func url(forRelativePath path: String) -> URL {
        root.appending(path: path)
    }

    /// Moves a finished download into place, replacing any older copy. Returns the relative path to store.
    /// `fileExtension` overrides the format's usual one, for audiobooks, whose type is only known from the response.
    public func store(downloaded file: URL, bookID: UUID, format: BookFile.Format, fileExtension: String? = nil) throws -> String {
        try prepareRoot()
        let directory = directory(for: bookID)
        try? FileManager.default.removeItem(at: directory)  // An older copy and its unzipped pages.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "book.\(fileExtension ?? Self.fileExtension(for: format))"
        try FileManager.default.moveItem(at: file, to: directory.appending(path: name))
        return "\(bookID.uuidString)/\(name)"
    }

    /// Moves a finished audiobook download into place: one audio file, named by its type, or for a folder-based
    /// audiobook, which Grimmory sends as a zip, a `tracks` folder. Returns the relative path to store.
    public func store(downloadedAudiobook file: URL, bookID: UUID, mimeType: String?) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        let magic = try handle.read(upToCount: 4)
        try handle.close()
        guard magic == Data([0x50, 0x4B, 0x03, 0x04]) else {
            return try store(downloaded: file, bookID: bookID, format: .audiobook,
                             fileExtension: Self.audioExtension(forMIMEType: mimeType))
        }
        let zip = try store(downloaded: file, bookID: bookID, format: .audiobook, fileExtension: "zip")
        let tracks = directory(for: bookID).appending(path: "tracks", directoryHint: .isDirectory)
        try FileManager.default.unzipItem(at: url(forRelativePath: zip), to: tracks)
        try? FileManager.default.removeItem(at: url(forRelativePath: zip))
        return "\(bookID.uuidString)/tracks"
    }

    /// AVFoundation picks a local file's decoder by its extension.
    static func audioExtension(forMIMEType mimeType: String?) -> String {
        switch mimeType?.lowercased() {
        case "audio/mpeg", "audio/mp3": "mp3"
        case "audio/flac", "audio/x-flac": "flac"
        case "audio/wav", "audio/x-wav": "wav"
        case "audio/aac": "aac"
        default: "m4b"  // audio/mp4, audio/x-m4b, audio/x-m4a, or unknown.
        }
    }

    /// The unzipped EPUB folder the reader opens, unzipping on first use.
    public func unzippedEPUB(relativePath: String) throws -> URL {
        let file = url(forRelativePath: relativePath)
        let folder = file.deletingLastPathComponent().appending(path: "epub", directoryHint: .isDirectory)
        let marker = folder.appending(path: ".complete")
        if FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) { return folder }

        // Unzip into a scratch folder and rename, so an interrupted unzip never looks finished.
        let scratch = file.deletingLastPathComponent().appending(path: "epub-unzipping", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.unzipItem(at: file, to: scratch)
        try Data().write(to: scratch.appending(path: ".complete"))
        try FileManager.default.moveItem(at: scratch, to: folder)
        return folder
    }

    public func removeFiles(for bookID: UUID) {
        try? FileManager.default.removeItem(at: directory(for: bookID))
    }

    private func prepareRoot() throws {
        guard !FileManager.default.fileExists(atPath: root.path(percentEncoded: false)) else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var root = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    static func fileExtension(for format: BookFile.Format) -> String {
        switch format {
        case .epub: "epub"
        case .pdf: "pdf"
        case .cbx: "cbz"
        case .audiobook: "m4b"
        case .other: "bin"
        }
    }
}

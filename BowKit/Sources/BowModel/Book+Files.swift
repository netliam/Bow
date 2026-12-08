import Foundation

extension BowSchemaV2.Book {
    /// The file Bow opens: the EPUB if there is one, else the PDF, else the audiobook. Comics and other formats
    /// aren't readable yet.
    public var readableFile: BookFile? {
        files.first { $0.format == .epub } ?? files.first { $0.format == .pdf } ?? files.first { $0.format == .audiobook }
    }

    /// Opens in the audio player rather than the reader.
    public var isAudiobook: Bool { readableFile?.format == .audiobook }
}

extension BowSchemaV2.ReadingProgress {
    /// Where an audiobook is, kept in the fields an EPUB uses (as Grimmory keeps a PDF's page in its position
    /// field), so no new stored fields are needed: `cfi` holds the position in the whole book in milliseconds,
    /// `spineIndex` the track, and `href` the position in that track.
    public var audioPosition: (positionMs: Int64, trackIndex: Int?, trackPositionMs: Int64?)? {
        get {
            guard let positionMs = cfi.flatMap(Int64.init) else { return nil }
            return (positionMs, spineIndex, href.flatMap(Int64.init))
        }
        set {
            cfi = newValue.map { String($0.positionMs) }
            spineIndex = newValue?.trackIndex
            href = newValue?.trackPositionMs.map(String.init)
        }
    }
}

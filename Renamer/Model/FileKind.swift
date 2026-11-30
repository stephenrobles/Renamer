import Foundation
import UniformTypeIdentifiers

/// The kinds of file Renamer knows how to read. Anything else is left alone: a name can only be
/// as good as what the app could see inside the file.
nonisolated enum FileKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case image
    case pdf
    case document
    case media

    var id: String { rawValue }

    var label: String {
        switch self {
        case .image: "Images"
        case .pdf: "PDFs"
        case .document: "Documents"
        case .media: "Audio & Video"
        }
    }

    var detail: String {
        switch self {
        case .image: "Photos, screenshots and graphics, named from what they show and any text in them."
        case .pdf: "Named from their text, or from the first page when it is a scan."
        case .document: "Text, Markdown, RTF, Word, Pages, Keynote, Numbers, Excel, PowerPoint, CSV, subtitles, email and web pages."
        case .media: "Recordings are named from what is said in them, video also from a frame, and tagged music from its tags."
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .document: "doc.text"
        case .media: "play.rectangle"
        }
    }

    /// Document types are an explicit list on purpose. Source code, configuration files and the
    /// like are text too, but renaming them breaks whatever refers to them.
    private static let documentExtensions: Set<String> = [
        // Plain writing and markup people read as documents.
        "txt", "text", "md", "markdown", "mdown", "mkd", "mkdn", "rst", "adoc", "asciidoc", "org", "textile",
        "tex", "latex", "wiki", "nfo", "fountain", "taskpaper", "opml",
        // Subtitles, captions and lyrics.
        "srt", "vtt", "sbv", "ass", "ssa", "sub", "smi", "sami", "ttml", "dfxp", "lrc",
        // Word processing, slides and spreadsheets.
        "rtf", "doc", "docx", "docm", "dotx", "odt", "pages", "numbers", "key", "ppt", "pptx", "pptm", "pps", "ppsx",
        "odp", "xls", "xlsx", "xlsm", "ods", "csv", "tsv", "tab",
        // Web pages, books, mail, calendar and contacts.
        "html", "htm", "webarchive", "epub", "fb2", "eml", "emlx", "ics", "vcf",
    ]

    /// Audio and video formats macOS has no type for (it cannot play them), so that they are
    /// still recognised as media rather than passed over as unknown files.
    private static let mediaExtensions: Set<String> = [
        "mkv", "mka", "mks", "ogv", "oga", "ogm", "m2ts", "mts", "m2t", "vob", "rm", "rmvb", "divx", "xvid",
        "f4v", "asf", "ape", "wv", "tta", "dsf", "dff", "ac3", "dts", "weba", "spx", "3g2", "mxf", "mpc",
    ]

    static func of(_ url: URL) -> FileKind? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        if documentExtensions.contains(ext) { return .document }
        // Every type that claims the extension, not only the one the system prefers, and the type
        // the file itself reports. An installed app can declare its own type for "mp3" or "mov"
        // that says nothing about being audio or video, and the file would otherwise be passed
        // over as an unknown kind.
        var types = UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil)
        if let reported = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType { types.append(reported) }
        // An extension shared with source code (".ts" is both a video stream and TypeScript)
        // stays out: renaming code breaks whatever refers to it.
        if types.contains(where: { $0.conforms(to: .sourceCode) || $0.conforms(to: .script) }) { return nil }
        if types.contains(where: { $0.conforms(to: .pdf) }) { return .pdf }
        if types.contains(where: { $0.conforms(to: .image) }) { return .image }
        if mediaExtensions.contains(ext) || types.contains(where: { $0.conforms(to: .audiovisualContent) }) { return .media }
        return nil
    }

    /// Names that are a download or copy still in flight, or an app's scratch file.
    static func isTemporaryName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix(".") || lower.hasPrefix("~$") { return true }
        for suffix in [".part", ".partial", ".download", ".crdownload", ".tmp", ".temp", ".opdownload"] where lower.hasSuffix(suffix) { return true }
        return false
    }
}

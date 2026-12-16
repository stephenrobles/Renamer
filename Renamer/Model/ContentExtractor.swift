import AVFoundation
import AppKit
import ImageIO
import PDFKit
import QuickLookThumbnailing
import Vision

/// What the app could learn about a file, ready to hand to the language model.
nonisolated struct FileContent: @unchecked Sendable {
    var kind: FileKind
    /// Text from the file itself, or recognised in its image.
    var text = ""
    /// What is said at the start of a recording.
    var transcript = ""
    /// The picture, first page or video frame, when there is one.
    var image: CGImage?
    /// Short facts from the file's metadata, such as an embedded title.
    var hints: [String] = []
    /// A date from inside the file (when a photo was taken), preferred over the file's own.
    var contentDate: Date?

    /// False when there is nothing a name could honestly be based on.
    var hasSubstance: Bool {
        image != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 || transcript.count >= 12 || !hints.isEmpty
    }
}

nonisolated enum ExtractionError: LocalizedError {
    case unreadable
    case passwordProtected

    var errorDescription: String? {
        switch self {
        case .unreadable: "The file couldn't be opened."
        case .passwordProtected: "The PDF is password protected."
        }
    }
}

/// Reads enough of a file to describe it: text where the format has text, a picture where it
/// doesn't, and whatever descriptive metadata it carries. Everything stays on this Mac.
nonisolated enum ContentExtractor {
    /// Characters of text kept per file. The model's context is a few thousand tokens, and the
    /// opening of a document says what it is.
    static let textLimit = 6000
    private static let imageSize = 1024

    @concurrent
    static func extract(_ url: URL, kind: FileKind) async throws -> FileContent {
        var content = FileContent(kind: kind)
        switch kind {
        case .image:
            try await readImage(url, into: &content)
        case .pdf:
            try await readPDF(url, into: &content)
        case .document:
            await readDocument(url, into: &content)
        case .media:
            try await readMedia(url, into: &content)
        }
        content.text = tidy(content.text)
        return content
    }

    // MARK: - Images

    private static func readImage(_ url: URL, into content: inout FileContent) async throws {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            content.image = thumbnail(from: source, maxPixel: imageSize)
            // Small type in a screenshot does not survive the model-sized image; read it larger.
            if let large = thumbnail(from: source, maxPixel: 2400) {
                content.text = await recognizeText(in: large)
            }
            content.contentDate = dateTaken(from: source)
        }
        if content.image == nil {
            // SVG and other formats ImageIO does not draw.
            content.image = await quickLookImage(url)
            if let image = content.image { content.text = await recognizeText(in: image) }
        }
        guard content.image != nil else { throw ExtractionError.unreadable }
    }

    private static func dateTaken(from source: CGImageSource) -> Date? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: taken) else { return nil }
        // Burst shots share a second; the fraction keeps them in order.
        let fraction = (exif[kCGImagePropertyExifSubsecTimeOriginal] as? String).flatMap { Double("0." + $0) } ?? 0
        return date.addingTimeInterval(fraction)
    }

    /// When a photo or video was taken, without reading anything else of it.
    static func dateTaken(_ url: URL, kind: FileKind) async -> Date? {
        switch kind {
        case .image:
            return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(dateTaken(from:))
        case .media:
            guard let item = try? await AVURLAsset(url: url).load(.creationDate) else { return nil }
            return try? await item.load(.dateValue)
        case .pdf, .document:
            return nil
        }
    }

    private static func thumbnail(from source: CGImageSource, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func recognizeText(in image: CGImage) async -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        guard let observations = try? await request.perform(on: image) else { return "" }
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// What Vision's classifier sees in a picture, for systems where the language model cannot
    /// look at images itself.
    static func labels(for image: CGImage) async -> [String] {
        let request = ClassifyImageRequest()
        guard let observations = try? await request.perform(on: image) else { return [] }
        return observations.filter { $0.confidence > 0.35 }.prefix(6).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    private static func quickLookImage(_ url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url,
                                                   size: CGSize(width: imageSize, height: imageSize),
                                                   scale: 1,
                                                   representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }

    // MARK: - PDFs

    private static func readPDF(_ url: URL, into content: inout FileContent) async throws {
        guard let document = PDFDocument(url: url) else { throw ExtractionError.unreadable }
        guard !document.isLocked else { throw ExtractionError.passwordProtected }

        if let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, isMeaningful(title) {
            content.hints.append("Title in the PDF's properties: \(title)")
        }
        if let author = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, isMeaningful(author) {
            content.hints.append("Author: \(author)")
        }
        if document.pageCount > 0 {
            content.hints.append(document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages")
        }

        var text = ""
        for index in 0..<min(document.pageCount, 10) {
            guard text.count < textLimit else { break }
            if let pageText = document.page(at: index)?.string { text += pageText + "\n" }
        }
        content.text = text

        // A scan has no text layer: look at the first page instead.
        if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 80, let page = document.page(at: 0) {
            let rendered = page.thumbnail(of: CGSize(width: 1600, height: 1600), for: .mediaBox)
            if let image = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                content.image = image
                content.text = await recognizeText(in: image)
            }
        }
    }

    // MARK: - Documents

    /// Formats that are read through their Quick Look preview rather than as text.
    private static let previewOnly: Set<String> = [
        "pages", "numbers", "key", "ppt", "pptx", "pptm", "pps", "ppsx", "odp", "xls", "xlsx", "xlsm", "ods",
        "webarchive", "epub", "docm", "dotx",
    ]

    private static func readDocument(_ url: URL, into content: inout FileContent) async {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "csv", "tsv", "tab":
            content.text = readPlainText(url)
            // Rows of values read as noise to the model unless it knows they are a table.
            if let header = content.text.split(whereSeparator: \.isNewline).first {
                content.hints.append("The file is a spreadsheet of records, one per line. Column headers: \(header.prefix(300))")
            }
        case "html", "htm":
            let html = readPlainText(url, bytes: 200_000)
            if let title = firstMatch(in: html, pattern: "<title[^>]*>(.*?)</title>"), isMeaningful(title) {
                content.hints.append("Page title: \(decodingEntities(title))")
            }
            content.text = strippingTags(html)
        case "rtf", "doc", "docx", "odt":
            if let attributed = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) {
                content.text = attributed.string
            }
        case "srt", "vtt", "sbv", "sub", "ass", "ssa", "smi", "sami", "ttml", "dfxp", "lrc":
            content.text = spokenLines(in: readPlainText(url, bytes: 120_000), format: ext)
            if !content.text.isEmpty {
                content.hints.append(ext == "lrc" ? "The file holds the lyrics of a song, line by line."
                                                  : "The file holds subtitles: the words spoken in a video or recording.")
            }
        case "eml", "emlx":
            readEmail(url, into: &content)
        case "ics":
            let lines = unfolded(readPlainText(url))
            content.hints.append("The file is a calendar event or set of events.")
            content.text = lines.filter { $0.hasPrefix("SUMMARY") || $0.hasPrefix("LOCATION") || $0.hasPrefix("DESCRIPTION") || $0.hasPrefix("DTSTART") }
                .map(valueOfProperty).joined(separator: "\n")
        case "vcf":
            let lines = unfolded(readPlainText(url))
            content.hints.append("The file is a contact card or set of contact cards.")
            content.text = lines.filter { $0.hasPrefix("FN") || $0.hasPrefix("ORG") || $0.hasPrefix("TITLE") }
                .map(valueOfProperty).joined(separator: "\n")
        case "opml", "fb2":
            content.text = strippingTags(readPlainText(url, bytes: 200_000))
        default:
            // Every other document format on the list is plain writing.
            if !previewOnly.contains(ext) { content.text = readPlainText(url) }
        }
        // iWork, Office slides and sheets, ebooks, and anything the readers above came back
        // empty for: use the Quick Look preview of the first page.
        if content.text.trimmingCharacters(in: .whitespacesAndNewlines).count < 12, let image = await quickLookImage(url) {
            content.image = image
            content.text = await recognizeText(in: image)
        }
    }

    /// The words in a subtitle, caption or lyrics file, without cue numbers, timings and styling.
    static func spokenLines(in text: String, format: String) -> String {
        var lines: [String] = []
        switch format {
        case "ass", "ssa":
            // "Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,The words" — the text is the tenth field.
            for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("Dialogue:") {
                let fields = line.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                if fields.count == 10 { lines.append(String(fields[9])) }
            }
        case "smi", "sami", "ttml", "dfxp":
            return strippingTags(text)
        default:
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.contains("-->") || line.allSatisfy(\.isNumber) { continue }
                if line == "WEBVTT" || line.hasPrefix("NOTE") || line.hasPrefix("STYLE") || line.hasPrefix("Kind:") || line.hasPrefix("Language:") { continue }
                // SubViewer cue times ("0:00:01.000,0:00:04.000") and MicroDVD frames ("{10}{50}").
                if line.range(of: #"^\d+:\d\d:\d\d[.,]\d+,\d+:\d\d:\d\d[.,]\d+$"#, options: .regularExpression) != nil { continue }
                lines.append(line)
            }
        }
        // Inline styling: <i>…</i>, {\an8}, {10}{50}, and LRC's [00:12.34] time tags.
        let joined = lines.joined(separator: "\n")
        return joined.replacingOccurrences(of: #"<[^>]+>|\{[^}]*\}|\[[0-9:.]+\]|\\N"#, with: " ", options: .regularExpression)
    }

    /// A saved email: who it is from and its subject, then the start of the body.
    private static func readEmail(_ url: URL, into content: inout FileContent) {
        let raw = readPlainText(url, bytes: 120_000)
        let parts = raw.components(separatedBy: "\n\n")
        let headers = unfolded(parts.first ?? "")
        content.hints.append("The file is a saved email.")
        for (prefix, label) in [("Subject:", "Subject"), ("From:", "From"), ("Date:", "Sent")] {
            if let line = headers.first(where: { $0.lowercased().hasPrefix(prefix.lowercased()) }) {
                let value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                // Encoded-word subjects ("=?UTF-8?B?…?=") mean nothing to the model.
                if !value.isEmpty, !value.contains("=?") { content.hints.append("\(label): \(value.prefix(200))") }
            }
        }
        let body = parts.dropFirst().joined(separator: "\n\n")
        // Skip bodies that are still transfer-encoded; the headers carry the name then.
        if body.range(of: #"(?m)^[A-Za-z0-9+/=]{60,}$"#, options: .regularExpression) == nil {
            content.text = strippingTags(body)
        }
    }

    /// iCalendar, vCard and mail headers wrap long values onto lines that start with a space.
    private static func unfolded(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = raw.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(String(raw))
            }
        }
        return lines
    }

    /// "SUMMARY;LANGUAGE=en:Team offsite" → "Summary: Team offsite".
    private static func valueOfProperty(_ line: String) -> String {
        guard let colon = line.firstIndex(of: ":") else { return line }
        let name = line[..<colon].split(separator: ";").first.map(String.init) ?? ""
        let labels = ["SUMMARY": "Event", "LOCATION": "Where", "DESCRIPTION": "Notes", "DTSTART": "Starts", "FN": "Name", "ORG": "Organization", "TITLE": "Title"]
        let value = line[line.index(after: colon)...].replacingOccurrences(of: "\\n", with: " ").replacingOccurrences(of: "\\,", with: ",")
        return "\(labels[name] ?? name): \(value)"
    }

    private static func readPlainText(_ url: URL, bytes: Int = 48_000) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: bytes), !data.isEmpty else { return "" }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let hasUTF16Mark = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        // Binary data under a text extension (a VobSub ".sub", say) is not something to read.
        if !hasUTF16Mark, data.prefix(4096).contains(0) { return "" }
        var converted: NSString?
        NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: nil)
        return (converted as String?) ?? String(decoding: data, as: UTF8.self)
    }

    private static func strippingTags(_ html: String) -> String {
        var text = html
        for pattern in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<head[\\s\\S]*?</head>", "<!--[\\s\\S]*?-->", "<[^>]+>"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return decodingEntities(text)
    }

    private static func decodingEntities(_ text: String) -> String {
        var result = text
        for (entity, character) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " ", "&mdash;": "—", "&ndash;": "–"] {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Audio and video

    private static func readMedia(_ url: URL, into content: inout FileContent) async throws {
        let asset = AVURLAsset(url: url)
        if let metadata = try? await asset.load(.commonMetadata) {
            let fields: [(AVMetadataIdentifier, String)] = [
                (.commonIdentifierTitle, "Title"),
                (.commonIdentifierArtist, "Artist"),
                (.commonIdentifierAlbumName, "Album"),
                (.commonIdentifierDescription, "Description"),
            ]
            for (identifier, label) in fields {
                guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first,
                      let value = try? await item.load(.stringValue), isMeaningful(value) else { continue }
                content.hints.append("\(label): \(value.prefix(200))")
            }
        }
        // A tagged song already says what it is; anything else is listened to. A recording with
        // no speech (music, silence) simply comes back empty.
        if !content.hints.contains(where: { $0.hasPrefix("Title:") }) {
            let spoken = await SpeechReader.transcript(of: asset)
            if spoken.split(separator: " ").count >= 3 { content.transcript = String(spoken.prefix(2500)) }
        }

        let duration = (try? await asset.load(.duration).seconds) ?? 0
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video), !videoTracks.isEmpty else {
            // A format AVFoundation cannot open (MKV, for one) may still have a Quick Look
            // preview, if an app that plays it is installed.
            if content.transcript.isEmpty, content.hints.isEmpty, let preview = await quickLookImage(url) {
                content.image = preview
                content.text = await recognizeText(in: preview)
            }
            // No audio either: the system cannot decode the file at all. Say so, rather than
            // leaving it looking like a recording with nothing in it.
            let hasAudio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
            if !hasAudio, !content.hasSubstance { throw NamingError.cannotOpen }
            return
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: imageSize, height: imageSize)
        // A little way in: the very first frame is often black or a title card.
        let seconds = duration.isFinite && duration > 0 ? min(duration * 0.15, 8) : 0
        if let frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image {
            content.image = frame
            content.text = await recognizeText(in: frame)
        }
    }

    // MARK: - Helpers

    /// Metadata fields are often left at whatever the exporting app put there.
    private static func isMeaningful(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        let lower = trimmed.lowercased()
        for junk in ["untitled", "microsoft word", "document1", "unknown", "powerpoint presentation", "scanned document"] where lower.hasPrefix(junk) { return false }
        return true
    }

    /// Collapses runs of blank lines and spaces, then cuts to the limit.
    private static func tidy(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
            .filter { !$0.isEmpty }
        return String(lines.joined(separator: "\n").prefix(textLimit))
    }
}

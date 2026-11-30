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
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
                content.contentDate = formatter.date(from: taken)
            }
        }
        if content.image == nil {
            // SVG and other formats ImageIO does not draw.
            content.image = await quickLookImage(url)
            if let image = content.image { content.text = await recognizeText(in: image) }
        }
        guard content.image != nil else { throw ExtractionError.unreadable }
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

    private static func readDocument(_ url: URL, into content: inout FileContent) async {
        switch url.pathExtension.lowercased() {
        case "txt", "text", "md", "markdown":
            content.text = readPlainText(url)
        case "csv", "tsv":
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
        default:
            break
        }
        // iWork, Office slides and sheets, ebooks, and anything the readers above came back
        // empty for: use the Quick Look preview of the first page.
        if content.text.trimmingCharacters(in: .whitespacesAndNewlines).count < 12, let image = await quickLookImage(url) {
            content.image = image
            content.text = await recognizeText(in: image)
        }
    }

    private static func readPlainText(_ url: URL, bytes: Int = 48_000) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: bytes), !data.isEmpty else { return "" }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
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

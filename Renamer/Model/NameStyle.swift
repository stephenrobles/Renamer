import Foundation

/// How the words of a generated name are joined and capitalised.
nonisolated enum NameStyle: String, CaseIterable, Identifiable, Sendable, Codable {
    case title
    case sentence
    case hyphens
    case underscores

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: "Title Case"
        case .sentence: "Sentence case"
        case .hyphens: "lowercase-with-hyphens"
        case .underscores: "lowercase_with_underscores"
        }
    }

    var separator: String {
        switch self {
        case .title, .sentence: " "
        case .hyphens: "-"
        case .underscores: "_"
        }
    }
}

nonisolated enum NameLength: String, CaseIterable, Identifiable, Sendable, Codable {
    case short
    case medium
    case long

    var id: String { rawValue }

    var label: String {
        switch self {
        case .short: "Short"
        case .medium: "Medium"
        case .long: "Long"
        }
    }

    var maxWords: Int {
        switch self {
        case .short: 4
        case .medium: 6
        case .long: 9
        }
    }
}

/// Where the file's date goes in the new name, if anywhere.
nonisolated enum DatePlacement: String, CaseIterable, Identifiable, Sendable, Codable {
    case none
    case start
    case end

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "None"
        case .start: "At the start"
        case .end: "At the end"
        }
    }
}

/// How the date is written when one is added: ISO 8601 with hyphens, or its compact form.
nonisolated enum DateFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case iso
    case compact

    var id: String { rawValue }

    /// The pattern as people know it, for the picker: "YYYY-MM-DD", "YYYYMMDD".
    var label: String {
        switch self {
        case .iso: "YYYY-MM-DD"
        case .compact: "YYYYMMDD"
        }
    }

    var pattern: String {
        switch self {
        case .iso: "yyyy-MM-dd"
        case .compact: "yyyyMMdd"
        }
    }
}

/// Everything that shapes a name, captured as a value so work off the main actor sees one
/// consistent set of choices.
nonisolated struct NamingOptions: Sendable, Equatable {
    var style: NameStyle = .title
    var length: NameLength = .medium
    var date: DatePlacement = .none
    var dateFormat: DateFormat = .iso
    var customInstructions = ""
    /// A sequence number is added afterwards, so the model is told to leave numbering alone.
    var isNumbered = false
}

/// How the files in one place are named and which kinds of file are touched there. The Naming
/// pane edits the app-wide rules; a watched folder can carry rules of its own instead.
nonisolated struct FolderRules: Codable, Equatable, Hashable, Sendable {
    var style: NameStyle = .title
    var length: NameLength = .medium
    var date: DatePlacement = .none
    var dateFormat: DateFormat = .iso
    var customInstructions = ""
    var kinds: Set<FileKind> = Set(FileKind.allCases)

    init(style: NameStyle = .title, length: NameLength = .medium, date: DatePlacement = .none,
         dateFormat: DateFormat = .iso, customInstructions: String = "", kinds: Set<FileKind> = Set(FileKind.allCases)) {
        self.style = style
        self.length = length
        self.date = date
        self.dateFormat = dateFormat
        self.customInstructions = customInstructions
        self.kinds = kinds
    }

    /// Saved rules from an older or newer version keep working: anything missing or not
    /// understood falls back to the standard choice instead of losing the folder.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = (try? container.decode(NameStyle.self, forKey: .style)) ?? .title
        length = (try? container.decode(NameLength.self, forKey: .length)) ?? .medium
        date = (try? container.decode(DatePlacement.self, forKey: .date)) ?? .none
        dateFormat = (try? container.decode(DateFormat.self, forKey: .dateFormat)) ?? .iso
        customInstructions = (try? container.decode(String.self, forKey: .customInstructions)) ?? ""
        if let names = try? container.decode([String].self, forKey: .kinds) {
            kinds = Set(names.compactMap(FileKind.init))
        } else {
            kinds = Set(FileKind.allCases)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(style, forKey: .style)
        try container.encode(length, forKey: .length)
        try container.encode(date, forKey: .date)
        try container.encode(dateFormat, forKey: .dateFormat)
        try container.encode(customInstructions, forKey: .customInstructions)
        try container.encode(kinds.map(\.rawValue).sorted(), forKey: .kinds)
    }

    private enum CodingKeys: String, CodingKey {
        case style, length, date, dateFormat, customInstructions, kinds
    }

    var options: NamingOptions {
        NamingOptions(style: style, length: length, date: date, dateFormat: dateFormat, customInstructions: customInstructions)
    }

    /// One line for the folder list: "lowercase-with-hyphens · Short · date first · PDFs only".
    var summary: String {
        var parts = [style.label, length.label]
        switch date {
        case .none: break
        case .start: parts.append(dateFormat == .compact ? "YYYYMMDD first" : "date first")
        case .end: parts.append(dateFormat == .compact ? "YYYYMMDD last" : "date last")
        }
        if !customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("own instructions") }
        if kinds.count < FileKind.allCases.count {
            let names = FileKind.allCases.filter(kinds.contains).map(\.label)
            parts.append(names.isEmpty ? "no files" : names.joined(separator: ", ") + " only")
        }
        return parts.joined(separator: " · ")
    }
}

/// Turns whatever the model replied into a clean file name. The model supplies the words; the
/// separators, capitalisation, length and date are applied here so they are always exactly what
/// the settings say.
nonisolated enum NameFormatter {
    /// Longest base name (without extension) the app will produce.
    static let maxLength = 100

    /// How far past the requested length a title may run before it is cut.
    static let wordSlack = 2

    private static let smallWords: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "nor", "of", "on", "or", "the", "to", "via", "vs", "with"]

    /// The base name (no extension) for a model reply, or nil if nothing usable is left.
    static func baseName(from reply: String, fileExtension: String, options: NamingOptions, date: Date?) -> String? {
        var words = words(in: reply, fileExtension: fileExtension, keepPunctuation: options.style == .title || options.style == .sentence)
        // The model is asked for `maxWords` and usually complies; a word or two over is better
        // kept than cut ("How to Repot a Fiddle Leaf Fig"), so only a real overrun is trimmed.
        let limit = options.length.maxWords + wordSlack
        if words.count > limit {
            words = Array(words.prefix(limit))
            // Cutting mid-phrase can leave "Report on the": drop what dangles.
            while let last = words.last, smallWords.contains(last.lowercased()), words.count > 1 { words.removeLast() }
        }
        // "Pool Ball Image.jpg": the extension already says what kind of file it is.
        if words.count >= 3, let last = words.last, ["image", "picture", "file"].contains(last.lowercased()) { words.removeLast() }
        if options.isNumbered { words = withoutCounters(words) }
        guard !words.isEmpty else { return nil }

        let styled: [String]
        switch options.style {
        case .title:
            styled = words.enumerated().map { index, word in titleCased(word, isFirst: index == 0) }
        case .sentence:
            styled = words.enumerated().map { index, word in index == 0 ? capitalizingFirst(word) : word }
        case .hyphens, .underscores:
            styled = words.map { $0.lowercased() }
        }

        var base = styled.joined(separator: options.style.separator)
        if base.count > maxLength {
            base = String(base.prefix(maxLength)).trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
        }
        if let date, options.date != .none {
            let stamp = dateStamp(date, format: options.dateFormat)
            // A hyphenated date reads best joined with the style's own separator.
            base = options.date == .start ? stamp + options.style.separator + base : base + options.style.separator + stamp
        }
        return base.isEmpty ? nil : base
    }

    /// Drops a counter the model made up ("001 Harbor at Dusk"): it can't know a file's place in
    /// the sequence. Only zero-padded numbers at either end, so "Chapter 12" keeps its number.
    private static func withoutCounters(_ words: [String]) -> [String] {
        func isCounter(_ word: String) -> Bool {
            word.count <= 6 && word.first == "0" && word.allSatisfy { $0.isASCII && $0.isNumber }
        }
        var kept = words
        while kept.count > 1, let first = kept.first, isCounter(first) { kept.removeFirst() }
        while kept.count > 1, let last = kept.last, isCounter(last) { kept.removeLast() }
        return kept
    }

    /// A name Renamer gave, without the date and sequence number on its ends: told to the model
    /// as the current name, they would find their way into the new title. A year stays.
    static func withoutStamps(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let stamp = #"(\d{4}-\d{2}-\d{2}|\d{8}|0\d{1,5}|(?!(?:19|20)\d\d(?!\d))\d{3,6})"#
        var trimmed = base
        for _ in 0..<2 {
            trimmed = trimmed.replacingOccurrences(of: "^" + stamp + "[ _-]+", with: "", options: .regularExpression)
            trimmed = trimmed.replacingOccurrences(of: "[ _-]+" + stamp + "$", with: "", options: .regularExpression)
        }
        return RenameEngine.fileName(base: trimmed, extension: ext)
    }

    static func dateStamp(_ date: Date, format: DateFormat = .iso) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format.pattern
        return formatter.string(from: date)
    }

    /// The words of the model's reply: first line only, with labels, quotes, markup and a
    /// trailing file extension removed.
    static func words(in reply: String, fileExtension: String, keepPunctuation: Bool) -> [String] {
        var line = reply.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        for label in ["title:", "file name:", "filename:", "name:", "suggested name:"] where line.lowercased().hasPrefix(label) {
            line = String(line.dropFirst(label.count))
        }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”‘’`*#.").union(.whitespaces))

        let ext = fileExtension.lowercased()
        if !ext.isEmpty, line.lowercased().hasSuffix("." + ext) {
            line = String(line.dropLast(ext.count + 1))
        }
        line = line.replacingOccurrences(of: "&", with: " and ")

        var words: [String] = []
        var current = ""
        let characters = Array(line)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if (character == "'" || character == "’"), !current.isEmpty {
                // Keep "Don't" whole; for separator styles the apostrophe just disappears.
                if keepPunctuation { current.append("’") }
            } else if character == "-", keepPunctuation, !current.isEmpty, next.isLetter || next.isNumber {
                // "Wi-Fi" and "follow-up" stay one word when words are separated by spaces.
                current.append(character)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "’")) }.filter { !$0.isEmpty }
    }

    private static func titleCased(_ word: String, isFirst: Bool) -> String {
        // Leave "iPhone", "NASA" and "Q3" as the model wrote them.
        if word.dropFirst().contains(where: \.isUppercase) || word.contains(where: \.isNumber) { return word }
        if !isFirst, smallWords.contains(word.lowercased()) { return word.lowercased() }
        return capitalizingFirst(word)
    }

    private static func capitalizingFirst(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.uppercased() + word.dropFirst()
    }

    /// A name the user typed in the preview list, made safe for the file system.
    static func sanitized(_ base: String) -> String {
        var cleaned = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        cleaned = String(cleaned.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return String(cleaned.prefix(200))
    }
}

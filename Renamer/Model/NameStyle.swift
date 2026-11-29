import Foundation

/// How the words of a generated name are joined and capitalised.
nonisolated enum NameStyle: String, CaseIterable, Identifiable, Sendable {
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

nonisolated enum NameLength: String, CaseIterable, Identifiable, Sendable {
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
nonisolated enum DatePlacement: String, CaseIterable, Identifiable, Sendable {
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

/// Everything that shapes a name, captured as a value so work off the main actor sees one
/// consistent set of choices.
nonisolated struct NamingOptions: Sendable, Equatable {
    var style: NameStyle = .title
    var length: NameLength = .medium
    var date: DatePlacement = .none
    var customInstructions = ""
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
            let stamp = dateStamp(date)
            // A hyphenated date reads best joined with the style's own separator.
            base = options.date == .start ? stamp + options.style.separator + base : base + options.style.separator + stamp
        }
        return base.isEmpty ? nil : base
    }

    static func dateStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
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

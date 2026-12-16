import Foundation

/// Numbering a folder's files in sequence: 001, 002, 003… The model names one file at a time and
/// never sees the others, so it can't count; the numbers are worked out here instead, once the
/// titles are in, and only for files that are really being renamed, so there are no gaps.
nonisolated struct SequenceNumbering: Equatable, Sendable {
    enum Position: String, CaseIterable, Identifiable, Sendable {
        case start
        case end

        var id: String { rawValue }

        var label: String {
            switch self {
            case .start: "At the start"
            case .end: "At the end"
            }
        }
    }

    enum Order: String, CaseIterable, Identifiable, Sendable {
        case name
        case created
        case taken

        var id: String { rawValue }

        var label: String {
            switch self {
            case .name: "Current name"
            case .created: "Date created"
            case .taken: "Date taken"
            }
        }
    }

    static let digitRange = 1...6
    static let startRange = 0...999_999

    var isOn = false
    var first = 1
    /// Shorter numbers are padded with zeros to this many digits; longer ones are left whole.
    var digits = 3
    var position: Position = .start
    var order: Order = .name

    func text(for number: Int) -> String {
        let plain = String(number)
        return String(repeating: "0", count: max(0, digits - plain.count)) + plain
    }

    /// The name with its number on the outside, beyond any date.
    func apply(_ number: Int, to base: String, separator: String) -> String {
        switch position {
        case .start: text(for: number) + separator + base
        case .end: base + separator + text(for: number)
        }
    }

    /// The number for each file, in list order. Each folder counts from the first number; a file
    /// that isn't being renamed gets none and leaves no gap.
    func numbers(for files: [(folder: String, isIncluded: Bool)]) -> [Int?] {
        var next: [String: Int] = [:]
        return files.map { file in
            guard isOn, file.isIncluded else { return nil }
            let number = next[file.folder] ?? first
            next[file.folder] = number + 1
            return number
        }
    }
}

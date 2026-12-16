import Foundation
import Observation

/// One rename the app made, kept so it can be put back.
nonisolated struct RenameRecord: Codable, Identifiable, Hashable, Sendable {
    enum Source: String, Codable, Sendable {
        case batch
        case watch
    }

    var id = UUID()
    var date = Date()
    var directory: String
    var oldName: String
    var newName: String
    var source: Source
    var batchID: UUID?
    var isUndone = false

    var currentURL: URL { URL(fileURLWithPath: directory).appendingPathComponent(isUndone ? oldName : newName) }
    var folderName: String { (directory as NSString).lastPathComponent }
}

nonisolated enum UndoError: LocalizedError {
    case fileMissing(String)
    case nameTaken(String)
    case noAccess(String)

    var errorDescription: String? {
        switch self {
        case .fileMissing(let name): "“\(name)” is no longer in the folder, so it can't be renamed back."
        case .nameTaken(let name): "Another file is now called “\(name)”."
        case .noAccess(let folder): "Renamer no longer has access to “\(folder)”. Choose or add the folder again, then undo."
        }
    }
}

/// The log of renames, newest first, saved between launches.
@MainActor @Observable
final class RenameHistory {
    static let shared = RenameHistory()

    private(set) var records: [RenameRecord] = []
    nonisolated static let limit = 500

    private let fileURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Renamer", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("history.json")
    }()

    private init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL), let saved = try? decoder.decode([RenameRecord].self, from: data) {
            records = saved
        }
    }

    @discardableResult
    func add(from oldURL: URL, to newURL: URL, source: RenameRecord.Source, batchID: UUID? = nil) -> RenameRecord {
        add([(oldURL, newURL)], source: source, batchID: batchID)[0]
    }

    /// Records a set of renames made together. All of them are kept, however many there are, so
    /// that the whole run can be undone.
    @discardableResult
    func add(_ renames: [(from: URL, to: URL)], source: RenameRecord.Source, batchID: UUID? = nil) -> [RenameRecord] {
        let added = renames.map {
            RenameRecord(directory: $0.to.deletingLastPathComponent().path, oldName: $0.from.lastPathComponent,
                         newName: $0.to.lastPathComponent, source: source, batchID: batchID)
        }
        guard !added.isEmpty else { return [] }
        records.insert(contentsOf: added.reversed(), at: 0)
        records = Self.trimmed(records)
        save()
        return added
    }

    /// The newest `limit` records, or the whole of the latest run when it is longer than that.
    nonisolated static func trimmed(_ records: [RenameRecord]) -> [RenameRecord] {
        // A watched folder can slip a rename in while a long run is under way, so count to the
        // run's last record rather than to the first one that isn't part of it.
        guard let run = records.first(where: { $0.batchID != nil })?.batchID,
              let last = records.lastIndex(where: { $0.batchID == run }) else { return Array(records.prefix(limit)) }
        return Array(records.prefix(max(limit, last + 1)))
    }

    func record(_ id: UUID?) -> RenameRecord? {
        guard let id else { return nil }
        return records.first { $0.id == id }
    }

    /// Gives the file its old name back. Returns where it is afterwards.
    @discardableResult
    func undo(_ id: UUID) throws -> URL {
        guard let index = records.firstIndex(where: { $0.id == id }), !records[index].isUndone else {
            throw UndoError.fileMissing("")
        }
        let record = records[index]
        let directory = URL(fileURLWithPath: record.directory)
        let current = directory.appendingPathComponent(record.newName)
        let original = directory.appendingPathComponent(record.oldName)
        let manager = FileManager.default
        guard manager.fileExists(atPath: current.path) else {
            // Either the file moved on, or the sandbox no longer lets the app see the folder.
            if !manager.isReadableFile(atPath: directory.path) { throw UndoError.noAccess(record.folderName) }
            throw UndoError.fileMissing(record.newName)
        }
        let caseOnly = record.oldName.lowercased() == record.newName.lowercased()
        if !caseOnly, manager.fileExists(atPath: original.path) { throw UndoError.nameTaken(record.oldName) }
        do {
            try RenameEngine.move(current, to: original)
        } catch let error as CocoaError where error.code == .fileWriteNoPermission || error.code == .fileReadNoPermission {
            throw UndoError.noAccess(record.folderName)
        }
        RenameEngine.unmark(original)
        records[index].isUndone = true
        save()
        return original
    }

    /// Gives a set of files their old names back together, so files that traded names can.
    func undoAll(_ ids: [UUID]) -> [Result<URL, Error>] {
        let positions = Dictionary(records.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let manager = FileManager.default
        var results: [Result<URL, Error>] = Array(repeating: .failure(UndoError.fileMissing("")), count: ids.count)
        var moves: [(place: Int, record: Int, move: RenamePlan.Move)] = []
        for (place, id) in ids.enumerated() {
            guard let position = positions[id], !records[position].isUndone else { continue }
            let record = records[position]
            let directory = URL(fileURLWithPath: record.directory)
            let current = directory.appendingPathComponent(record.newName)
            guard manager.fileExists(atPath: current.path) else {
                results[place] = .failure(manager.isReadableFile(atPath: directory.path)
                    ? UndoError.fileMissing(record.newName) : UndoError.noAccess(record.folderName))
                continue
            }
            moves.append((place, position, .init(from: current, to: directory.appendingPathComponent(record.oldName))))
        }
        for (entry, outcome) in zip(moves, RenamePlan.perform(moves.map(\.move))) {
            results[entry.place] = outcome
            if case .success(let url) = outcome {
                RenameEngine.unmark(url)
                records[entry.record].isUndone = true
            }
        }
        save()
        return results
    }

    func clear() {
        records = []
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

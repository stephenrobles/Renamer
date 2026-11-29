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
    private static let limit = 500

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
        let record = RenameRecord(directory: newURL.deletingLastPathComponent().path,
                                  oldName: oldURL.lastPathComponent,
                                  newName: newURL.lastPathComponent,
                                  source: source,
                                  batchID: batchID)
        records.insert(record, at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
        save()
        return record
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

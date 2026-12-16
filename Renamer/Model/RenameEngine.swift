import Foundation

/// Renaming one file: read it, ask for a name, make the name unique, move the file.
nonisolated enum RenameEngine {
    /// Extended attribute left on every file Renamer names, so it can tell its own work apart.
    private static let markAttribute = "fm.beard.renamer.named"

    /// Reads the file and returns the base name (no extension) the model suggests for it,
    /// already styled. Not yet checked against what else is in the folder.
    @concurrent
    static func suggestBaseName(for url: URL, kind: FileKind, options: NamingOptions) async throws -> String {
        let content = try await ContentExtractor.extract(url, kind: kind)
        guard content.hasSubstance else { throw NamingError.nothingToRead }
        try Task.checkCancellation()
        let currentName = isMarked(url) ? NameFormatter.withoutStamps(url.lastPathComponent) : url.lastPathComponent
        let reply = try await NameGenerator.title(for: content, currentName: currentName, options: options)
        let date = options.date == .none ? nil : (content.contentDate ?? creationDate(of: url))
        guard let base = NameFormatter.baseName(from: reply, fileExtension: url.pathExtension, options: options, date: date) else {
            throw NamingError.noUsableName
        }
        return base
    }

    static func creationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    static func fileName(base: String, extension ext: String) -> String {
        ext.isEmpty ? base : base + "." + ext
    }

    /// `base`, or `base 2`, `base 3`… so the file doesn't collide with a neighbour or with a
    /// name already promised to another file. Nothing is ever overwritten.
    static func uniqueBase(_ base: String, for url: URL, separator: String, reserved: Set<String> = []) -> String {
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let ownName = url.lastPathComponent.lowercased()
        var candidate = base
        var number = 2
        while true {
            let name = fileName(base: candidate, extension: ext)
            let key = name.lowercased()
            if key == ownName { return candidate }
            if !reserved.contains(key), !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
                return candidate
            }
            candidate = base + separator + String(number)
            number += 1
        }
    }

    /// Renames the file in place, keeping its extension, and returns where it is now.
    static func rename(_ url: URL, toBase base: String) throws -> URL {
        let target = url.deletingLastPathComponent().appendingPathComponent(fileName(base: base, extension: url.pathExtension))
        try move(url, to: target)
        return target
    }

    static func move(_ url: URL, to target: URL) throws {
        guard target.lastPathComponent != url.lastPathComponent else { return }
        if target.lastPathComponent.lowercased() == url.lastPathComponent.lowercased() {
            // A change of capitals only. FileManager sees the destination as existing, so go
            // straight to rename(2), which handles it.
            guard Darwin.rename(url.path, target.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            return
        }
        try FileManager.default.moveItem(at: url, to: target)
    }

    // MARK: - Marking

    static func mark(_ url: URL) {
        let value = Array("1".utf8)
        _ = setxattr(url.path, markAttribute, value, value.count, 0, 0)
    }

    static func unmark(_ url: URL) {
        _ = removexattr(url.path, markAttribute, 0)
    }

    static func isMarked(_ url: URL) -> Bool {
        getxattr(url.path, markAttribute, nil, 0, 0, 0) >= 0
    }
}

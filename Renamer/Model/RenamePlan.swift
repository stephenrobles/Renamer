import Foundation

/// Renaming a set of files together, where one file's new name can be another's current one.
/// Numbering a folder a second time does this all the time: 001 becomes 002 and 002 becomes 001.
/// Nothing is ever overwritten.
nonisolated enum RenamePlan {
    struct Move: Sendable {
        var from: URL
        var to: URL
    }

    /// Where each file ends up: its new base name, or `base 2`, `base 3`… when that is taken by
    /// a file outside the set or already promised to one in it.
    static func targets(for files: [(url: URL, base: String)], separator: String) -> [URL] {
        let current = Set(files.map { key($0.url) })
        func target(_ file: (url: URL, base: String), _ base: String) -> URL {
            file.url.deletingLastPathComponent()
                .appendingPathComponent(RenameEngine.fileName(base: base, extension: file.url.pathExtension))
        }
        // A file that keeps its name has first claim on it.
        var claimed = Set(files.filter { target($0, $0.base).lastPathComponent == $0.url.lastPathComponent }.map { key($0.url) })
        return files.map { file in
            let wanted = target(file, file.base)
            if wanted.lastPathComponent == file.url.lastPathComponent { return wanted }
            var candidate = wanted
            var number = 2
            while claimed.contains(key(candidate))
                || (!current.contains(key(candidate)) && FileManager.default.fileExists(atPath: candidate.path)) {
                candidate = target(file, file.base + separator + String(number))
                number += 1
            }
            claimed.insert(key(candidate))
            return candidate
        }
    }

    /// Carries out the moves in whatever order keeps every name free when it is needed. Files
    /// that trade names in a circle go by way of a temporary one.
    static func perform(_ moves: [Move]) -> [Result<URL, Error>] {
        var results: [Result<URL, Error>?] = Array(repeating: nil, count: moves.count)
        var location = moves.map(\.from)
        var holder: [String: Int] = [:]
        for (index, move) in moves.enumerated() { holder[key(move.from)] = index }

        func finish(_ index: Int) {
            let move = moves[index]
            let sitsThere = key(location[index]) == key(move.to)
            do {
                if !sitsThere, FileManager.default.fileExists(atPath: move.to.path) {
                    throw UndoError.nameTaken(move.to.lastPathComponent)
                }
                try RenameEngine.move(location[index], to: move.to)
                holder[key(location[index])] = nil
                location[index] = move.to
                results[index] = .success(move.to)
            } catch {
                // Waiting under a temporary name: give it back the one it came with.
                if location[index] != move.from, !FileManager.default.fileExists(atPath: move.from.path) {
                    try? RenameEngine.move(location[index], to: move.from)
                }
                results[index] = .failure(error)
            }
        }

        for start in moves.indices where results[start] == nil {
            var chain = [start]
            var inChain: Set<Int> = [start]
            while let index = chain.last {
                let wanted = key(moves[index].to)
                if let other = holder[wanted], other != index, results[other] == nil {
                    if !inChain.contains(other) {
                        chain.append(other)
                        inChain.insert(other)
                        continue
                    }
                    // A circle. Step one file aside so the others can move up.
                    let aside = temporaryURL(for: location[other])
                    if (try? RenameEngine.move(location[other], to: aside)) != nil {
                        holder[wanted] = nil
                        location[other] = aside
                    }
                }
                finish(index)
                chain.removeLast()
                inChain.remove(index)
            }
        }
        return results.map { $0 ?? .failure(CocoaError(.fileWriteUnknown)) }
    }

    /// File names are compared the way the Mac's file system does, ignoring case.
    private static func key(_ url: URL) -> String { url.path.lowercased() }

    private static func temporaryURL(for url: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent + " renaming-" + UUID().uuidString.prefix(8)
        return url.deletingLastPathComponent().appendingPathComponent(RenameEngine.fileName(base: base, extension: url.pathExtension))
    }
}

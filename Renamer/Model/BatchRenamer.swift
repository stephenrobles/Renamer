import Foundation
import Observation

/// Renaming every file in one chosen folder. Holds the folder, the list of files in it and how
/// far along the work is; the window draws straight from this.
@MainActor @Observable
final class BatchRenamer {
    static let shared = BatchRenamer()

    enum Phase: Equatable {
        /// No folder chosen.
        case empty
        case scanning
        /// Files listed, nothing asked of the model yet.
        case ready
        /// Asking the model for names (and renaming as it goes, when there is no preview).
        case working
        /// Suggested names on screen, waiting for the go-ahead.
        case review
        case finished
    }

    struct Item: Identifiable {
        enum Status: Equatable {
            case waiting
            case working
            case proposed
            case renamed
            case unchanged
            case undone
            case skipped(String)
            case failed(String)
        }

        let id = UUID()
        /// Where the file is now; follows it through a rename and an undo.
        var url: URL
        let originalName: String
        let kind: FileKind
        /// Folder path relative to the chosen folder, empty at the top level.
        let subfolder: String
        var status: Status = .waiting
        /// The suggested name without its extension. Editable while reviewing.
        var proposedBase = ""
        var isIncluded = true
        var recordID: UUID?

        var fileExtension: String { url.pathExtension }
    }

    /// A file in the folder that is not offered for renaming, and why, so the window can say.
    nonisolated struct LeftOut: Identifiable, Sendable {
        enum Reason: Sendable {
            /// A kind Renamer reads, but switched off in Naming.
            case switchedOff(FileKind)
            case unknownKind
        }

        let id = UUID()
        var name: String
        var subfolder: String
        var reason: Reason
    }

    private(set) var folder: URL?
    private(set) var phase: Phase = .empty
    var items: [Item] = []
    /// Files in the folder that aren't a kind Renamer reads, or whose kind is switched off.
    private(set) var unsupportedCount = 0
    /// Those files by name (the first few hundred), for the window to list.
    private(set) var leftOut: [LeftOut] = []
    /// Files left out because Renamer named them before.
    private(set) var alreadyNamedCount = 0
    private(set) var completedCount = 0
    /// True while the current run is renaming files rather than collecting suggestions.
    private(set) var isApplying = false
    var errorMessage: String?

    @ObservationIgnored private var folderAccess: ScopedAccess?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var batchID = UUID()
    /// Bumped whenever the list is replaced, so a run that was reading a file at the time knows
    /// its row numbers no longer mean anything.
    @ObservationIgnored private var listGeneration = 0
    /// Names promised to other files in this run, per folder, so two files never get the same one.
    @ObservationIgnored private var reserved: [String: Set<String>] = [:]

    private var settings: AppSettings { AppSettings.shared }

    private init() {}

    var isBusy: Bool { phase == .scanning || phase == .working }
    var selectedCount: Int { items.filter { $0.status == .proposed && $0.isIncluded }.count }
    var renamedCount: Int { items.filter { $0.status == .renamed }.count }
    var canUndo: Bool { phase == .finished && renamedCount > 0 }

    // MARK: - Choosing a folder

    func choose(_ url: URL) {
        task?.cancel()
        // Hold the new permission before letting go of the old one, in case they overlap.
        let newAccess = ScopedAccess(url: url)
        folderAccess = newAccess
        folder = url
        settings.lastFolderBookmark = ScopedAccess.bookmark(for: url)
        rescan()
    }

    /// Brings back the folder from the previous launch, if the app can still reach it.
    func restoreLastFolder() {
        guard folder == nil, let bookmark = settings.lastFolderBookmark, let restored = ScopedAccess.resolve(bookmark) else { return }
        folderAccess = restored
        folder = restored.url
        rescan()
    }

    func clear() {
        task?.cancel()
        listGeneration += 1
        folderAccess = nil
        folder = nil
        items = []
        leftOut = []
        phase = .empty
        settings.lastFolderBookmark = nil
    }

    /// Lists the folder again. Called when the folder, the subfolder switch or the file types change.
    func rescan() {
        guard let folder else { return }
        task?.cancel()
        listGeneration += 1
        phase = .scanning
        errorMessage = nil
        let recursive = settings.includeSubfolders
        let kinds = settings.enabledKinds
        let skipNamed = settings.skipAlreadyNamed
        task = Task {
            let result = await Self.scan(folder, recursive: recursive, kinds: kinds, skipNamed: skipNamed)
            guard !Task.isCancelled else { return }
            items = result.files.map { Item(url: $0.url, originalName: $0.url.lastPathComponent, kind: $0.kind, subfolder: $0.subfolder) }
            unsupportedCount = result.unsupported
            leftOut = result.leftOut
            alreadyNamedCount = result.alreadyNamed
            completedCount = 0
            phase = .ready
        }
    }

    private nonisolated struct ScanResult: Sendable {
        struct File: Sendable {
            var url: URL
            var kind: FileKind
            var subfolder: String
        }

        var files: [File] = []
        var leftOut: [LeftOut] = []
        var unsupported = 0
        var alreadyNamed = 0
    }

    @concurrent
    private nonisolated static func scan(_ folder: URL, recursive: Bool, kinds: Set<FileKind>, skipNamed: Bool) async -> ScanResult {
        listFiles(in: folder, recursive: recursive, kinds: kinds, skipNamed: skipNamed)
    }

    private nonisolated static func listFiles(in folder: URL, recursive: Bool, kinds: Set<FileKind>, skipNamed: Bool) -> ScanResult {
        var result = ScanResult()
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: options) else { return result }
        let rootComponents = folder.standardizedFileURL.pathComponents.count
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            guard !FileKind.isTemporaryName(url.lastPathComponent) else { continue }
            let components = url.standardizedFileURL.pathComponents
            let subfolder = components.dropFirst(rootComponents).dropLast().joined(separator: "/")
            let recognised = FileKind.of(url)
            guard let kind = recognised, kinds.contains(kind) else {
                result.unsupported += 1
                if result.leftOut.count < 300 {
                    result.leftOut.append(LeftOut(name: url.lastPathComponent, subfolder: subfolder,
                                                  reason: recognised.map { .switchedOff($0) } ?? .unknownKind))
                }
                continue
            }
            if skipNamed, RenameEngine.isMarked(url) {
                result.alreadyNamed += 1
                continue
            }
            result.files.append(.init(url: url, kind: kind, subfolder: subfolder))
        }
        result.files.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return result
    }

    // MARK: - Naming

    /// Asks the model for a name for every file. With the preview on, the names are shown and
    /// nothing is touched until `applyReviewed()`; with it off, each file is renamed as its name arrives.
    func start() {
        guard phase == .ready, !items.isEmpty else { return }
        guard NameGenerator.status == .ready else {
            errorMessage = NameGenerator.status.detail
            return
        }
        let preview = settings.previewFirst
        let options = settings.namingOptions
        batchID = UUID()
        reserved = [:]
        completedCount = 0
        errorMessage = nil
        isApplying = !preview
        phase = .working
        let generation = listGeneration
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Renaming files")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            for index in items.indices {
                if Task.isCancelled { break }
                items[index].status = .working
                let url = items[index].url
                let outcome: Result<String, Error>
                do {
                    outcome = .success(try await RenameEngine.suggestBaseName(for: url, kind: items[index].kind, options: options))
                } catch {
                    outcome = .failure(error)
                }
                // Another folder was chosen while this file was being read: this run is over.
                guard generation == listGeneration else { return }
                if Task.isCancelled {
                    items[index].status = .waiting
                    break
                }
                switch outcome {
                case .success(let base):
                    let directory = url.deletingLastPathComponent().path
                    let unique = RenameEngine.uniqueBase(base, for: url, separator: options.style.separator, reserved: reserved[directory] ?? [])
                    items[index].proposedBase = unique
                    let newName = RenameEngine.fileName(base: unique, extension: url.pathExtension)
                    if newName == url.lastPathComponent {
                        items[index].status = .unchanged
                    } else if preview {
                        reserved[directory, default: []].insert(newName.lowercased())
                        items[index].status = .proposed
                    } else {
                        do {
                            try apply(index)
                        } catch {
                            items[index].status = .failed(error.localizedDescription)
                        }
                    }
                case .failure(let error):
                    items[index].status = Self.status(for: error)
                }
                completedCount += 1
            }
            isApplying = false
            if preview, items.contains(where: { $0.status == .proposed }) {
                phase = .review
            } else if items.contains(where: { $0.status != .waiting }) {
                phase = .finished
            } else {
                phase = .ready
            }
        }
    }

    /// Renames the files whose suggested names are still checked.
    func applyReviewed() {
        guard phase == .review else { return }
        isApplying = true
        phase = .working
        completedCount = 0
        for index in items.indices where items[index].status == .proposed {
            if items[index].isIncluded {
                do {
                    try apply(index)
                } catch {
                    items[index].status = .failed(error.localizedDescription)
                }
            } else {
                items[index].status = .unchanged
            }
        }
        isApplying = false
        phase = .finished
    }

    private func apply(_ index: Int) throws {
        let item = items[index]
        let cleaned = NameFormatter.sanitized(item.proposedBase)
        guard !cleaned.isEmpty else { throw NamingError.noUsableName }
        // Checked against the folder again: time has passed since the name was suggested.
        let base = RenameEngine.uniqueBase(cleaned, for: item.url, separator: settings.style.separator)
        let newURL = try RenameEngine.rename(item.url, toBase: base)
        guard newURL != item.url else {
            items[index].status = .unchanged
            return
        }
        RenameEngine.mark(newURL)
        let record = RenameHistory.shared.add(from: item.url, to: newURL, source: .batch, batchID: batchID)
        items[index].url = newURL
        items[index].proposedBase = base
        items[index].recordID = record.id
        items[index].status = .renamed
    }

    /// Stops after the file in hand. Names already suggested stay on screen.
    func cancel() {
        guard phase == .working else { return }
        task?.cancel()
    }

    /// Puts every file from the last run back to the name it had.
    func undoAll() {
        var failures: [String] = []
        for index in items.indices where items[index].status == .renamed {
            guard let recordID = items[index].recordID else { continue }
            do {
                items[index].url = try RenameHistory.shared.undo(recordID)
                items[index].status = .undone
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if let first = failures.first {
            errorMessage = failures.count == 1 ? first : "\(failures.count) files couldn't be renamed back. \(first)"
        }
    }

    private static func status(for error: Error) -> Item.Status {
        if let naming = error as? NamingError, naming.isSkip {
            return .skipped(naming.localizedDescription)
        }
        return .failed(error.localizedDescription)
    }
}

import CoreServices
import Foundation
import Observation

/// A folder the app keeps an eye on. Files that were already there when it was added are left
/// alone; anything that arrives afterwards is renamed once it has stopped changing.
nonisolated struct WatchedFolder: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var path: String
    var isEnabled = true
    var includeSubfolders = false
    /// Security-scoped bookmark so the sandboxed app can keep using the folder after relaunch.
    var bookmark: Data?
    /// This folder's own naming rules. Nil, as for every folder saved before 1.1, means it
    /// follows the Naming pane.
    var rules: FolderRules?

    var url: URL { URL(fileURLWithPath: path) }
    var displayName: String { FileManager.default.displayName(atPath: path) }
    var displayPath: String { PathDisplay.abbreviated(path) }
    var exists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// One file the watcher has handled, for the activity list.
nonisolated struct WatchActivity: Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case working
        case renamed
        case skipped(String)
        case failed(String)
    }

    var id = UUID()
    var originalName: String
    var newName: String?
    var folderName: String
    var status: Status
    var date = Date()
    var recordID: UUID?
}

/// Watches folders with FSEvents and renames what lands in them.
///
/// "Lands" needs care. A file counts as a new arrival only if neither its path nor its identity
/// (device and inode) was known before: saving over an existing document gives the same path a
/// new inode, and renaming a file by hand gives the same inode a new path, and neither of those
/// is a new file. Every file present when a folder is first watched is known from the outset.
///
/// What is known is also written to disk (as hashes, not names), so that at the next launch the
/// files that turned up while Renamer wasn't running can be told apart by the same rule and
/// renamed then.
@MainActor @Observable
final class FolderWatcher {
    static let shared = FolderWatcher()

    private(set) var folders: [WatchedFolder] = [] {
        didSet { persistFolders() }
    }
    private(set) var activity: [WatchActivity] = []
    private(set) var isProcessing = false

    private nonisolated struct FileID: Hashable, Sendable {
        var device: Int32
        var inode: UInt64
    }

    private struct Candidate {
        var size: Int64
        var modified: timespec
        var firstSeen: Date
        var stableSince: Date
        var folderID: UUID
    }

    /// What exists only while a folder is actively being watched.
    private struct Session {
        /// The folder's real path, as FSEvents reports paths.
        var root: String
        var access: ScopedAccess?
        var stream: FSEventStreamRef?
        /// False until the files already in the folder have been recorded as known.
        var isReady = false
        var pending: [String] = []
    }

    @ObservationIgnored private var sessions: [UUID: Session] = [:]
    @ObservationIgnored private var contexts: [UUID: StreamContext] = [:]
    @ObservationIgnored private var knownPaths: Set<String> = []
    @ObservationIgnored private var knownIDs: Set<FileID> = []
    @ObservationIgnored private var candidates: [String: Candidate] = [:]
    @ObservationIgnored private var queue: [(url: URL, folderID: UUID)] = []
    @ObservationIgnored private var settleTimer: Timer?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var isActive = false
    /// Files waiting for their turn or being renamed right now. They count as known for live
    /// events but are left out of what is saved, so quitting before they are done doesn't lose them.
    @ObservationIgnored private var unfinished: [String: FileID] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private let defaults = UserDefaults.standard
    private static let foldersKey = "watchedFolders"
    /// A file must keep the same size and modification time for this long before it is picked up.
    static let settleTime: TimeInterval = 2

    private var settings: AppSettings { AppSettings.shared }

    private init() {
        if let data = defaults.data(forKey: Self.foldersKey),
           let saved = try? JSONDecoder().decode([WatchedFolder].self, from: data) {
            folders = saved
        }
    }

    var isWatching: Bool { folders.contains { $0.isEnabled } }

    /// Call once at launch: starts watching every enabled folder.
    func activate() {
        guard !isActive else { return }
        isActive = true
        // Renames from earlier launches stay listed, so they can still be undone.
        activity = RenameHistory.shared.records.lazy.filter { $0.source == .watch }.prefix(12).map {
            WatchActivity(originalName: $0.oldName, newName: $0.newName, folderName: $0.folderName,
                          status: .renamed, date: $0.date, recordID: $0.id)
        }
        for folder in folders where folder.isEnabled { startSession(for: folder, access: nil) }
    }

    // MARK: - Folder list

    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !folders.contains(where: { $0.path == path }) else { return }
        let folder = WatchedFolder(path: path, bookmark: ScopedAccess.bookmark(for: url))
        folders.append(folder)
        startSession(for: folder, access: ScopedAccess(url: url))
    }

    func remove(_ id: UUID) {
        stopSession(id)
        KnownStore.remove(id)
        folders.removeAll { $0.id == id }
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].isEnabled != enabled else { return }
        folders[index].isEnabled = enabled
        if enabled {
            startSession(for: folders[index], access: nil)
        } else {
            stopSession(id)
        }
    }

    /// The rules a folder is renamed by: its own if it has them, otherwise the Naming pane's.
    func rules(for id: UUID) -> FolderRules {
        folders.first { $0.id == id }?.rules ?? settings.standardRules
    }

    /// Gives a folder its own rules, or with nil puts it back on the Naming pane's. Takes effect
    /// for the next file that arrives; nothing already in the folder is touched.
    func setRules(_ id: UUID, _ rules: FolderRules?) {
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].rules != rules else { return }
        folders[index].rules = rules
    }

    func setIncludeSubfolders(_ id: UUID, _ include: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].includeSubfolders != include else { return }
        folders[index].includeSubfolders = include
        guard folders[index].isEnabled else { return }
        // Start over so the files in the newly covered (or dropped) subfolders are accounted for.
        let access = sessions[id]?.access
        stopSession(id)
        startSession(for: folders[index], access: access)
    }

    // MARK: - Sessions

    private func startSession(for folder: WatchedFolder, access existing: ScopedAccess?) {
        guard isActive, sessions[folder.id] == nil else { return }
        let access = existing ?? folder.bookmark.flatMap(ScopedAccess.resolve)
        let url = access?.url ?? folder.url
        guard let root = Self.realPath(url.path) else { return }

        let context = StreamContext(folderID: folder.id)
        contexts[folder.id] = context
        var session = Session(root: root, access: access)
        session.stream = Self.makeStream(root: root, context: context)
        sessions[folder.id] = session

        let id = folder.id
        let recursive = folder.includeSubfolders
        Task {
            let listing = await Self.listing(of: root, recursive: recursive, remembered: KnownStore.load(id))
            guard var current = sessions[id], current.root == root, !current.isReady else { return }
            knownPaths.formUnion(listing.knownPaths)
            knownIDs.formUnion(listing.knownIDs)
            current.isReady = true
            let pending = current.pending
            current.pending = []
            sessions[id] = current
            // Files that arrived while Renamer wasn't running go through the same checks as a
            // live arrival, as do events that came in while the folder was being listed.
            for path in listing.arrivals + pending { consider(path, folderID: id) }
            scheduleSave()
        }
    }

    private func stopSession(_ id: UUID) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        if let stream = session.stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        contexts[id] = nil
        let prefix = session.root + "/"
        knownPaths = knownPaths.filter { !$0.hasPrefix(prefix) }
        candidates = candidates.filter { $0.value.folderID != id }
        queue.removeAll { $0.folderID == id }
        unfinished = unfinished.filter { !$0.key.hasPrefix(prefix) }
        // Watching was stopped on purpose, so the next start is a fresh one: no catching up.
        KnownStore.remove(id)
    }

    private nonisolated static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private nonisolated static func makeStream(root: String, context: StreamContext) -> FSEventStreamRef? {
        var streamContext = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(context).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, folderEventsCallback, &streamContext, [root] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
        return stream
    }

    private nonisolated struct Listing: Sendable {
        var knownPaths: Set<String> = []
        var knownIDs: Set<FileID> = []
        /// Present now, but neither their path nor their identity was there at the last save.
        var arrivals: [String] = []
    }

    @concurrent
    private nonisolated static func listing(of root: String, recursive: Bool, remembered: KnownStore?) async -> Listing {
        listFiles(in: root, recursive: recursive, remembered: remembered)
    }

    private nonisolated static func listFiles(in root: String, recursive: Bool, remembered: KnownStore?) -> Listing {
        var listing = Listing()
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: options) else { return listing }
        let prefixLength = root.utf8.count + 1
        for case let url as URL in enumerator {
            let path = url.path
            guard let id = regularFileID(at: path) else { continue }
            if let remembered,
               !remembered.inodes.contains(id.inode),
               !remembered.pathHashes.contains(KnownStore.hash(path.utf8.dropFirst(prefixLength))),
               !RenameEngine.isMarked(url) {
                listing.arrivals.append(path)
            } else {
                listing.knownPaths.insert(path)
                listing.knownIDs.insert(id)
            }
        }
        return listing
    }

    /// The file's identity, or nil if there is no regular file at the path.
    private nonisolated static func regularFileID(at path: String) -> FileID? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }

    // MARK: - Events

    /// Called on the main queue by FSEvents with the paths that changed under a watched folder.
    fileprivate func handleEvents(folderID: UUID, paths: [String]) {
        guard var session = sessions[folderID] else { return }
        if !session.isReady {
            session.pending.append(contentsOf: paths)
            sessions[folderID] = session
            return
        }
        for path in paths { consider(path, folderID: folderID) }
        scheduleSave()
    }

    private func consider(_ path: String, folderID: UUID) {
        guard let session = sessions[folderID], let folder = folders.first(where: { $0.id == folderID }) else { return }
        let prefix = session.root + "/"
        guard path.hasPrefix(prefix) else { return }
        let components = path.dropFirst(prefix.count).split(separator: "/")
        guard let name = components.last.map(String.init) else { return }
        guard !components.contains(where: { $0.hasPrefix(".") }) else { return }
        if components.count > 1, !folder.includeSubfolders { return }

        var info = stat()
        guard lstat(path, &info) == 0 else {
            // Gone: renamed away or deleted. Its name is free for a future arrival.
            knownPaths.remove(path)
            candidates[path] = nil
            return
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return }
        let id = FileID(device: info.st_dev, inode: info.st_ino)
        if knownPaths.contains(path) || knownIDs.contains(id) {
            knownPaths.insert(path)
            knownIDs.insert(id)
            return
        }
        // Still downloading or copying under a temporary name; it will show up again under its real one.
        guard !FileKind.isTemporaryName(name) else { return }
        if components.count > 1, Self.isInsidePackage(root: session.root, components: components.dropLast()) { return }

        let url = URL(fileURLWithPath: path)
        guard let kind = FileKind.of(url), rules(for: folderID).kinds.contains(kind) else {
            // Not something Renamer names. Remember it so it is never looked at again.
            knownPaths.insert(path)
            knownIDs.insert(id)
            return
        }
        guard candidates[path] == nil else { return }
        let now = Date()
        candidates[path] = Candidate(size: Int64(info.st_size), modified: info.st_mtimespec, firstSeen: now, stableSince: now, folderID: folderID)
        startSettleTimer()
    }

    private nonisolated static func isInsidePackage(root: String, components: ArraySlice<Substring>) -> Bool {
        var url = URL(fileURLWithPath: root, isDirectory: true)
        for component in components {
            url.appendPathComponent(String(component), isDirectory: true)
            if (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true { return true }
        }
        return false
    }

    // MARK: - Settling

    private func startSettleTimer() {
        guard settleTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { FolderWatcher.shared.checkCandidates() }
        }
        timer.tolerance = 0.3
        settleTimer = timer
    }

    /// A download or copy shows up long before it is complete. Wait until the file has stopped changing.
    private func checkCandidates() {
        let now = Date()
        for (path, candidate) in candidates {
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                candidates[path] = nil
                continue
            }
            let size = Int64(info.st_size)
            let modified = info.st_mtimespec
            if size != candidate.size || modified.tv_sec != candidate.modified.tv_sec || modified.tv_nsec != candidate.modified.tv_nsec {
                var updated = candidate
                updated.size = size
                updated.modified = modified
                updated.stableSince = now
                candidates[path] = updated
            } else if size > 0, now.timeIntervalSince(candidate.stableSince) >= Self.settleTime {
                candidates[path] = nil
                let id = FileID(device: info.st_dev, inode: info.st_ino)
                knownPaths.insert(path)
                knownIDs.insert(id)
                unfinished[path] = id
                queue.append((URL(fileURLWithPath: path), candidate.folderID))
                startWorker()
            } else if size == 0, now.timeIntervalSince(candidate.firstSeen) > 600 {
                candidates[path] = nil
            }
        }
        if candidates.isEmpty {
            settleTimer?.invalidate()
            settleTimer = nil
        }
    }

    // MARK: - Renaming

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task {
            while !queue.isEmpty {
                // Right after login the model can still be loading. Wait for it rather than
                // failing the files that were caught up on.
                while NameGenerator.status != .ready, !queue.isEmpty {
                    try? await Task.sleep(for: .seconds(5))
                }
                guard !queue.isEmpty else { break }
                let next = queue.removeFirst()
                await rename(next.url, folderID: next.folderID)
                unfinished[next.url.path] = nil
                scheduleSave()
            }
            worker = nil
        }
    }

    private func rename(_ url: URL, folderID: UUID) async {
        guard sessions[folderID] != nil, let kind = FileKind.of(url), FileManager.default.fileExists(atPath: url.path) else { return }
        if settings.skipAlreadyNamed, RenameEngine.isMarked(url) { return }

        let folderName = folders.first { $0.id == folderID }?.displayName ?? url.deletingLastPathComponent().lastPathComponent
        var entry = WatchActivity(originalName: url.lastPathComponent, folderName: folderName, status: .working)
        activity.insert(entry, at: 0)
        isProcessing = true
        defer { isProcessing = false }
        let token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Renaming a file in a watched folder")
        defer { ProcessInfo.processInfo.endActivity(token) }

        let options = rules(for: folderID).options
        do {
            let suggested = try await RenameEngine.suggestBaseName(for: url, kind: kind, options: options)
            let base = RenameEngine.uniqueBase(suggested, for: url, separator: options.style.separator)
            let newURL = try RenameEngine.rename(url, toBase: base)
            knownPaths.insert(newURL.path)
            RenameEngine.mark(newURL)
            if newURL == url {
                entry.status = .skipped("Its name already fits.")
            } else {
                let record = RenameHistory.shared.add(from: url, to: newURL, source: .watch)
                entry.newName = newURL.lastPathComponent
                entry.recordID = record.id
                entry.status = .renamed
                if settings.notifyOnRename {
                    Notifier.post(title: "Renamed \(url.lastPathComponent)",
                                  body: "Now “\(newURL.lastPathComponent)” in \(folderName).",
                                  fileURL: newURL)
                }
            }
        } catch let error as NamingError where error.isSkip {
            entry.status = .skipped(error.localizedDescription)
        } catch {
            entry.status = .failed(error.localizedDescription)
        }
        entry.date = Date()
        if let index = activity.firstIndex(where: { $0.id == entry.id }) {
            activity[index] = entry
        }
        if activity.count > 50 { activity.removeLast(activity.count - 50) }
    }

    // MARK: - Persistence

    /// Writes what is known about each watched folder a moment from now, once changes settle.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            saveTask = nil
            saveKnownFiles()
        }
    }

    /// Call when the app is about to quit, and it is called on a short delay after every change.
    func saveKnownFiles() {
        let unfinishedPaths = Set(unfinished.keys).union(candidates.keys)
        let unfinishedInodes = Set(unfinished.values.map(\.inode))
        let inodes = Set(knownIDs.map(\.inode)).subtracting(unfinishedInodes)
        for (id, session) in sessions where session.isReady {
            let prefix = session.root + "/"
            var hashes: Set<UInt64> = []
            for path in knownPaths where path.hasPrefix(prefix) && !unfinishedPaths.contains(path) {
                hashes.insert(KnownStore.hash(path.utf8.dropFirst(prefix.utf8.count)))
            }
            KnownStore(pathHashes: hashes, inodes: inodes).save(id)
        }
    }

    private func persistFolders() {
        if let data = try? JSONEncoder().encode(folders) {
            defaults.set(data, forKey: Self.foldersKey)
        }
    }
}

/// What was in a watched folder the last time Renamer looked: a hash of each file's path within
/// the folder, and each file's inode number. Enough to recognise a newcomer, without keeping a
/// list of the user's file names.
nonisolated struct KnownStore: Sendable {
    var pathHashes: Set<UInt64>
    var inodes: Set<UInt64>

    private static let directory: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Renamer/Watched", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".known")
    }

    /// FNV-1a. Stable across launches, unlike `Hasher`.
    static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            value ^= UInt64(byte)
            value &*= 0x0000_0100_0000_01b3
        }
        return value
    }

    static func load(_ id: UUID) -> KnownStore? {
        guard let data = try? Data(contentsOf: file(id)), data.count >= 16, data.count % 8 == 0 else { return nil }
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: UInt64.self)) }
        let pathCount = Int(values[0]), inodeCount = Int(values[1])
        guard values.count == 2 + pathCount + inodeCount else { return nil }
        return KnownStore(pathHashes: Set(values[2..<(2 + pathCount)]), inodes: Set(values[(2 + pathCount)...]))
    }

    func save(_ id: UUID) {
        var values: [UInt64] = [UInt64(pathHashes.count), UInt64(inodes.count)]
        values.reserveCapacity(2 + pathHashes.count + inodes.count)
        values.append(contentsOf: pathHashes)
        values.append(contentsOf: inodes)
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: Self.file(id), options: .atomic)
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }
}

/// Carries the folder's id through the FSEvents C callback.
private nonisolated final class StreamContext: Sendable {
    let folderID: UUID
    init(folderID: UUID) { self.folderID = folderID }
}

private nonisolated func folderEventsCallback(_ stream: ConstFSEventStreamRef,
                                              _ info: UnsafeMutableRawPointer?,
                                              _ count: Int,
                                              _ eventPaths: UnsafeMutableRawPointer,
                                              _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
                                              _ eventIDs: UnsafePointer<FSEventStreamEventId>) {
    guard let info else { return }
    let folderID = Unmanaged<StreamContext>.fromOpaque(info).takeUnretainedValue().folderID
    let paths = (unsafeBitCast(eventPaths, to: NSArray.self) as? [String]) ?? []
    // The stream is scheduled on the main queue.
    MainActor.assumeIsolated {
        FolderWatcher.shared.handleEvents(folderID: folderID, paths: paths)
    }
}

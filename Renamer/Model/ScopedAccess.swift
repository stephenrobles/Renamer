import Foundation

/// Keeps a security-scoped folder usable for as long as this object lives. The sandbox only
/// lets the app into folders the user picked; a bookmark carries that permission to later launches.
nonisolated final class ScopedAccess: Sendable {
    let url: URL
    private let started: Bool

    init(url: URL) {
        self.url = url
        started = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if started { url.stopAccessingSecurityScopedResource() }
    }

    /// A bookmark that restores access in a later launch, if the folder is reachable now.
    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Resolves a bookmark and starts accessing it; nil when the folder is gone or access was refused.
    static func resolve(_ bookmark: Data) -> ScopedAccess? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return ScopedAccess(url: url)
    }
}

/// How a folder's location is shown in the window: with `~` for the home folder.
nonisolated enum PathDisplay {
    static func abbreviated(_ path: String) -> String {
        #if DEBUG
        // Screenshots are staged in a scratch folder; `--pretend-home <dir>` shows it as home.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--pretend-home"), index + 1 < arguments.count {
            let strip: (String) -> String = { $0.hasPrefix("/private/") ? String($0.dropFirst("/private".count)) : $0 }
            let home = strip(arguments[index + 1]), shown = strip(path)
            if shown.hasPrefix(home) { return "~" + shown.dropFirst(home.count) }
        }
        #endif
        return (path as NSString).abbreviatingWithTildeInPath
    }
}

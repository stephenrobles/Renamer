#if DEBUG
import AppKit
import QuartzCore

/// Launch flags for staging and testing a debug build from the command line, where nobody is
/// there to click through open panels:
///
///     open -a Renamer.app <folder> [<snapshot-folder>] --args [flags]
///
/// - `--watch <path>`: add a watched folder (it must also be passed to `open`, which is what
///   lets the sandboxed app into it); `--watch-subfolders` turns on its Subfolders option.
/// - `--tab rename|watch|naming`: the pane to show.
/// - `--run`: start on the opened folder as if the button had been clicked; `--apply` then
///   accepts the previewed names, and `--then-undo` undoes the run two seconds after it ends.
/// - `--snapshot <path>`: once a second, write a picture of the window and a text dump of the
///   app's state into that folder (also passed to `open`).
///
/// - `--appearance light|dark` and `--pretend-home <dir>` (show that folder as `~`), for
///   staging screenshots.
/// - `--reset`: forget watched folders, history and settings, then quit.
///
/// Settings can be overridden the usual way, e.g. `-previewFirst NO -nameStyle hyphens`.
@MainActor
enum DebugSupport {
    private static var snapshotDirectory: URL?
    private static var timer: Timer?

    static var snapshotPath: String? { value(after: "--snapshot") }

    static func value(after flag: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static func start() {
        let arguments = CommandLine.arguments
        if arguments.contains("--reset") {
            // Back to a first-launch state: no watched folders, no history, default settings.
            for folder in FolderWatcher.shared.folders { FolderWatcher.shared.remove(folder.id) }
            BatchRenamer.shared.clear()
            RenameHistory.shared.clear()
            if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
            NSApp.terminate(nil)
            return
        }
        for (index, argument) in arguments.enumerated() where argument == "--watch" && index + 1 < arguments.count {
            let watcher = FolderWatcher.shared
            watcher.add(URL(fileURLWithPath: arguments[index + 1], isDirectory: true))
            if arguments.contains("--watch-subfolders"), let folder = watcher.folders.last { watcher.setIncludeSubfolders(folder.id, true) }
        }
        if let tab = value(after: "--tab").flatMap(AppNavigation.Tab.init) { AppNavigation.shared.tab = tab }
        switch value(after: "--appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        if let path = snapshotPath {
            // An inactive window is drawn with greyed-out title bar buttons.
            NSApp.activate()
            snapshotDirectory = URL(fileURLWithPath: path, isDirectory: true)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { writeSnapshot() }
            }
        }
        guard arguments.contains("--run") else { return }
        Task {
            let batch = BatchRenamer.shared
            await wait(until: { batch.phase == .ready })
            writeSnapshot()
            batch.start()
            await wait(until: { batch.phase != .working }, timeout: 600)
            writeSnapshot()
            if batch.phase == .review, arguments.contains("--apply") {
                batch.applyReviewed()
                writeSnapshot()
            }
            if arguments.contains("--then-undo") {
                try? await Task.sleep(for: .seconds(2))
                batch.undoAll()
                writeSnapshot()
            }
        }
    }

    private static func wait(until condition: () -> Bool, timeout: TimeInterval = 30) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private static func writeSnapshot() {
        guard let directory = snapshotDirectory else { return }
        let batch = BatchRenamer.shared
        let watcher = FolderWatcher.shared
        let name = "\(AppNavigation.shared.tab.rawValue)-\(batch.phase)"

        var lines = ["model: \(NameGenerator.status)", "phase: \(batch.phase)  folder: \(batch.folder?.path ?? "-")",
                     "unsupported: \(batch.unsupportedCount)  alreadyNamed: \(batch.alreadyNamedCount)", "items:"]
        for item in batch.items {
            lines.append("  [\(item.status)] \(item.subfolder.isEmpty ? "" : item.subfolder + "/")\(item.originalName) -> \(item.proposedBase)")
        }
        lines.append("left out: " + batch.leftOut.map { "\($0.name) [\($0.reason)]" }.joined(separator: "; "))
        lines.append("watched: " + watcher.folders.map { "\($0.path) enabled=\($0.isEnabled) sub=\($0.includeSubfolders) bookmark=\($0.bookmark != nil)" }.joined(separator: "; "))
        lines.append("activity:")
        for entry in watcher.activity {
            lines.append("  [\(entry.status)] \(entry.originalName) -> \(entry.newName ?? "-")")
        }
        try? lines.joined(separator: "\n").write(to: directory.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)

        if let toolbar = NSApp.windows.first(where: { $0.title == "Renamer" })?.toolbar {
            let items = toolbar.items.map { "\($0.itemIdentifier.rawValue) visible=\($0.isVisible)" }
            try? items.joined(separator: "\n").write(to: directory.appendingPathComponent("toolbar.txt"), atomically: true, encoding: .utf8)
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Renamer" }) else { return }
        let file = directory.appendingPathComponent(name + ".png")
        if let data = Self.viewImage(window, scale: 2) {
            try? data.write(to: directory.appendingPathComponent(name + "@2x.png"), options: .atomic)
        }
        if let image = Self.windowImage(window) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file, options: .atomic)
            return
        }
        // Fallback: AppKit's own drawing of the view tree, which leaves out toolbar glass.
        if let data = Self.viewImage(window, scale: 1) { try? data.write(to: file, options: .atomic) }
    }

    /// AppKit's drawing of the window's views at a chosen scale. On a 1x display this is the
    /// only way to a Retina-sharp picture; it leaves out what the window server composites
    /// (the selected toolbar segment's glass), which `Tools/make-art.swift` draws back in.
    private static func viewImage(_ window: NSWindow, scale: CGFloat) -> Data? {
        guard let view = window.contentView?.superview ?? window.contentView else { return nil }
        // Layers are rasterised at the display's scale; ask them to redraw at the snapshot's.
        if scale > 1, let root = view.layer {
            var stack = [root]
            while let layer = stack.popLast() {
                // Only layers that draw themselves can be asked to draw again. One whose contents
                // were handed to it as a finished image (symbols, window buttons) would go blank.
                let holdsImage = layer.contents.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false
                if layer.contentsScale < scale, !holdsImage {
                    layer.contentsScale = scale
                    layer.setNeedsDisplay()
                }
                stack.append(contentsOf: layer.sublayers ?? [])
            }
            root.displayIfNeeded()
            CATransaction.flush()
        }
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// The window as the window server draws it, without its shadow. An app may capture its own
    /// windows without the Screen Recording permission; the call is no longer in the Swift SDK,
    /// hence the lookup by name.
    private static func windowImage(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        let includingWindow: UInt32 = 1 << 3, ignoreFraming: UInt32 = 1 << 0, bestResolution: UInt32 = 1 << 3
        let image = capture(.null, includingWindow, UInt32(window.windowNumber), ignoreFraming | bestResolution)?.takeRetainedValue()
        guard let image, image.width > 100 else { return nil }
        return image
    }
}
#endif

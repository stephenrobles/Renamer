#if DEBUG
import AppKit
import QuartzCore
import SwiftUI

/// Launch flags for staging and testing a debug build from the command line, where nobody is
/// there to click through open panels:
///
///     open -a Renamer.app <folder> [<snapshot-folder>] --args [flags]
///
/// - `--watch <path>`: add a watched folder (it must also be passed to `open`, which is what
///   lets the sandboxed app into it); `--watch-subfolders` turns on its Subfolders option.
/// - `--tab rename|watch|naming`: the pane to show.
/// - `--include-named`: list files Renamer has named before too, as Include Them does.
/// - `--uncheck <n>`: uncheck the nth suggestion before `--apply`.
/// - `--numbering-options`: show the numbering popover's contents in a window, for a snapshot.
/// - `--run`: start on the opened folder as if the button had been clicked; `--apply` then
///   accepts the previewed names, and `--then-undo` undoes the run two seconds after it ends.
/// - `--then-clear`: press Clear at the end (with or without `--run`), as the button does.
/// - `--snapshot <path>`: once a second, write a picture of the window and a text dump of the
///   app's state into that folder (also passed to `open`).
///
/// - `--appearance light|dark` and `--pretend-home <dir>` (show that folder as `~`), for
///   staging screenshots.
/// - `--self-test`: run the logic checks in `runSelfTestIfAsked()` and exit; run the executable
///   directly (`Renamer.app/Contents/MacOS/Renamer --self-test`) to see the output.
/// - `--reset`: forget watched folders, history and settings, then quit.
///
/// Settings can be overridden the usual way, e.g. `-previewFirst NO -nameStyle hyphens`.
@MainActor
enum DebugSupport {
    private static var snapshotDirectory: URL?
    private static var timer: Timer?
    private static var numberingPanel: NSWindow?

    static var snapshotPath: String? { value(after: "--snapshot") }

    static func value(after flag: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// `Renamer --self-test`: checks the logic that has no window to click (saved data from older
    /// versions, rule resolution, name formatting), prints one line per check and exits with the
    /// number of failures. Runs before anything else in the app starts.
    static func runSelfTestIfAsked() {
        guard CommandLine.arguments.contains("--self-test") else { return }
        var failures = 0
        func check(_ name: String, _ passed: Bool) {
            print(passed ? "PASS" : "FAIL", name)
            if !passed { failures += 1 }
        }
        let decoder = JSONDecoder()

        // A watched-folder list exactly as 1.0.x saved it: no "rules" key.
        let saved = #"[{"id":"0E2B6C3A-0F0B-4B1C-9E54-2B5C1A7D9F10","path":"/Users/someone/Downloads","isEnabled":true,"includeSubfolders":false}]"#
        let old = try? decoder.decode([WatchedFolder].self, from: Data(saved.utf8))
        check("1.0.x watched folders still load", old?.count == 1 && old?.first?.path == "/Users/someone/Downloads")
        check("a folder saved before 1.1 follows the Naming pane", old?.first?.rules == nil)

        // Rules round-trip, and survive missing or unknown values.
        let own = FolderRules(style: .hyphens, length: .short, date: .start, customInstructions: "Start with the vendor", kinds: [.pdf])
        let encoded = try? JSONEncoder().encode(own)
        check("rules round-trip", encoded.flatMap { try? decoder.decode(FolderRules.self, from: $0) } == own)
        let partial = try? decoder.decode(FolderRules.self, from: Data(#"{"style":"underscores"}"#.utf8))
        check("missing rule fields fall back to the standard ones", partial == FolderRules(style: .underscores))
        let odd = try? decoder.decode(FolderRules.self, from: Data(#"{"style":"zigzag","kinds":["pdf","hologram"]}"#.utf8))
        check("unknown values are dropped, not fatal", odd?.style == .title && odd?.kinds == [.pdf])

        var folder = WatchedFolder(path: "/tmp/x")
        folder.rules = own
        let again = (try? JSONEncoder().encode([folder])).flatMap { try? decoder.decode([WatchedFolder].self, from: $0) }
        check("a folder keeps its own rules across a save", again?.first?.rules == own)

        // The same model reply, named by two different sets of rules.
        let reply = "Invoice from Acme Plumbing LLC"
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        check("standard rules name in Title Case", NameFormatter.baseName(from: reply, fileExtension: "pdf", options: FolderRules().options, date: date) == "Invoice From Acme Plumbing LLC")
        let hyphenated = NameFormatter.baseName(from: reply, fileExtension: "pdf", options: own.options, date: date)
        check("a folder's own rules shape the name", hyphenated?.hasSuffix("-invoice-from-acme-plumbing-llc") == true && hyphenated?.first?.isNumber == true)
        check("the summary names what differs", own.summary == "lowercase-with-hyphens · Short · date first · own instructions · PDFs only")

        // 1.2: the compact ISO 8601 date (YYYYMMDD), and rules saved before it existed.
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 9, hour: 12).date!
        check("ISO date stays the default", NameFormatter.dateStamp(day) == "2026-12-09")
        check("compact date has no hyphens", NameFormatter.dateStamp(day, format: .compact) == "20261209")
        var compact = FolderRules(style: .title, date: .start, dateFormat: .compact)
        check("compact date leads a Title Case name", NameFormatter.baseName(from: reply, fileExtension: "pdf", options: compact.options, date: day) == "20261209 Invoice From Acme Plumbing LLC")
        compact.style = .underscores
        compact.date = .end
        check("compact date ends an underscored name", NameFormatter.baseName(from: reply, fileExtension: "pdf", options: compact.options, date: day) == "invoice_from_acme_plumbing_llc_20261209")
        check("compact date in the summary", compact.summary == "lowercase_with_underscores · Medium · YYYYMMDD last")
        let before = try? decoder.decode(FolderRules.self, from: Data(#"{"style":"hyphens","date":"start","kinds":["pdf"]}"#.utf8))
        check("rules saved by 1.1 keep the hyphenated date", before?.dateFormat == .iso && before?.date == .start)
        let withFormat = FolderRules(date: .end, dateFormat: .compact)
        check("date format round-trips", (try? JSONEncoder().encode(withFormat)).flatMap { try? decoder.decode(FolderRules.self, from: $0) } == withFormat)

        // 1.3: sequence numbers.
        var numbering = SequenceNumbering(isOn: true)
        check("numbers are padded", numbering.text(for: 7) == "007" && numbering.text(for: 1234) == "1234")
        check("number goes first", numbering.apply(1, to: "Harbor at Dusk", separator: " ") == "001 Harbor at Dusk")
        numbering.position = .end
        numbering.digits = 2
        check("number goes last", numbering.apply(12, to: "harbor-at-dusk", separator: "-") == "harbor-at-dusk-12")
        numbering.first = 5
        let given = numbering.numbers(for: [("", true), ("", false), ("", true), ("trip", true), ("", true), ("trip", true)])
        check("numbers leave no gaps and restart per folder", given == [5, nil, 6, 5, 7, 6])
        numbering.isOn = false
        check("no numbers when switched off", numbering.numbers(for: [("", true)]) == [nil])
        var numbered = FolderRules().options
        numbered.isNumbered = true
        check("a counter the model made up is dropped", NameFormatter.baseName(from: "001 Harbor at Dusk 02", fileExtension: "jpg", options: numbered, date: nil) == "Harbor at Dusk")
        check("a real number in the title stays", NameFormatter.baseName(from: "Chapter 12", fileExtension: "pdf", options: numbered, date: nil) == "Chapter 12")
        check("counters are only dropped when numbering", NameFormatter.baseName(from: "007 Movie Poster", fileExtension: "jpg", options: FolderRules().options, date: nil) == "007 Movie Poster")
        check("stamps come off an earlier name", NameFormatter.withoutStamps("003 2026-12-09 Harbor at Dusk.jpg") == "Harbor at Dusk.jpg"
            && NameFormatter.withoutStamps("harbor_at_dusk_20261209_120.jpg") == "harbor_at_dusk.jpg"
            && NameFormatter.withoutStamps("Budget 2024.xlsx") == "Budget 2024.xlsx")
        let long = String(repeating: "x", count: NameGenerator.instructionsLimit - 4) + "LAST" + "CUT"
        var wordy = FolderRules().options
        wordy.customInstructions = long
        let told = NameGenerator.instructions(for: wordy)
        check("instructions are used up to the limit", told.contains("LAST") && !told.contains("CUT"))

        // 1.3.1: a reply written in capitals follows the chosen style like any other.
        func named(_ reply: String, _ style: NameStyle = .title) -> String? {
            NameFormatter.baseName(from: reply, fileExtension: "mp4", options: FolderRules(style: style, length: .long).options, date: nil)
        }
        func checkNames(_ name: String, _ cases: [(String, String)], style: NameStyle = .title) {
            let wrong = cases.filter { named($0.0, style) != $0.1 }.map { "\($0.0) -> \(named($0.0, style) ?? "nil"), not \($0.1)" }
            check(([name] + wrong).joined(separator: "\n     "), wrong.isEmpty)
        }
        checkNames("a reply in capitals comes out in Title Case", [
            ("TIMELAPSE DOWNTOWN CONSTRUCTION WEEK 12", "Timelapse Downtown Construction Week 12"),
            ("TL HARBOR BRIDGE NIGHT 4K", "TL Harbor Bridge Night 4K"),
            ("BLUE LAKE", "Blue Lake"), ("SUNRISE", "Sunrise"), ("THE FOG AND THE BAY", "The Fog and the Bay"),
            ("TIME-LAPSE OF MT RAINIER", "Time-Lapse of Mt Rainier"), ("BLACK-AND-WHITE PORTRAIT", "Black-and-White Portrait"),
            ("LAKE TAHOE SUNRISE Time-Lapse", "Lake Tahoe Sunrise Time-Lapse"), ("DON'T WALK SIGN", "Don’t Walk Sign"),
            ("ÉTÉ À PARIS", "Été À Paris"),
        ])
        checkNames("acronyms survive a reply in capitals", [
            ("NASA LAUNCH ARTEMIS II", "NASA Launch Artemis II"), ("ACME PLUMBING LLC INVOICE Q3", "Acme Plumbing LLC Invoice Q3"),
            ("CHEST X-RAY PLAN B", "Chest X-Ray Plan B"),
        ])
        checkNames("a normal reply keeps the capitals it has", [
            ("NASA iPhone Budget Q3", "NASA iPhone Budget Q3"), ("NASA FAQ", "NASA FAQ"), ("NASA", "NASA"), ("IRS W-2 2024", "IRS W-2 2024"),
            ("IKEA Invoice", "IKEA Invoice"), ("CANON Camera Manual", "CANON Camera Manual"), ("USPS UPS Shipping Rates", "USPS UPS Shipping Rates"),
        ])
        checkNames("a reply in capitals comes out in Sentence case", [
            ("DOWNTOWN CONSTRUCTION WEEK 12", "Downtown construction week 12"), ("DAY IN A PARK WITH NASA", "Day in a park with NASA"),
            ("Letter from NASA about iPhone", "Letter from NASA about iPhone"),
        ], style: .sentence)
        checkNames("hyphenated names stay lowercase", [("LAKE TAHOE NASA", "lake-tahoe-nasa")], style: .hyphens)

        func record(_ batch: UUID?) -> RenameRecord {
            RenameRecord(directory: "/tmp", oldName: "a", newName: "b", source: batch == nil ? .watch : .batch, batchID: batch)
        }
        let (run, earlier) = (UUID(), UUID())
        let older = (0..<400).map { _ in record(earlier) }
        check("a run longer than the history limit can be undone whole",
              RenameHistory.trimmed((0..<700).map { _ in record(run) } + [record(nil)] + [record(run)] + older).count == 702)
        check("shorter runs leave the history at its limit", RenameHistory.trimmed((0..<200).map { _ in record(run) } + older).count == RenameHistory.limit)

        // Renaming files that take each other's names, for real, in a temporary folder.
        func inFolder(_ names: [String], _ body: (URL) -> Void) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("renamer-test-" + UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names { try? Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
            body(folder)
            try? FileManager.default.removeItem(at: folder)
        }
        /// File name → what was written in it, which is the name it started with.
        func contents(_ folder: URL) -> [String: String] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return Dictionary(uniqueKeysWithValues: names.map { ($0, (try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? "") })
        }
        func rename(_ folder: URL, _ pairs: [(String, String)]) {
            let files = pairs.map { (url: folder.appendingPathComponent($0.0), base: $0.1) }
            let targets = RenamePlan.targets(for: files, separator: " ")
            _ = RenamePlan.perform(zip(files, targets).map { .init(from: $0.url, to: $1) })
        }
        inFolder(["001.txt", "002.txt", "003.txt"]) { folder in
            rename(folder, [("001.txt", "002"), ("002.txt", "003"), ("003.txt", "001")])
            check("files trade names in a circle", contents(folder) == ["002.txt": "001.txt", "003.txt": "002.txt", "001.txt": "003.txt"])
        }
        inFolder(["001.txt", "002.txt", "003.txt"]) { folder in
            rename(folder, [("001.txt", "002"), ("002.txt", "003"), ("003.txt", "004")])
            check("a whole sequence shifts by one", contents(folder) == ["002.txt": "001.txt", "003.txt": "002.txt", "004.txt": "003.txt"])
        }
        inFolder(["a.txt", "b.txt", "Cat.txt", "cat 3.txt"]) { folder in
            rename(folder, [("a.txt", "cat"), ("b.txt", "Cat")])
            check("clashes get a number and nothing is overwritten", contents(folder) == ["cat 2.txt": "a.txt", "Cat 4.txt": "b.txt", "Cat.txt": "Cat.txt", "cat 3.txt": "cat 3.txt"])
        }
        inFolder(["cat.txt", "dog.txt"]) { folder in
            rename(folder, [("dog.txt", "cat"), ("cat.txt", "cat")])
            check("a file that keeps its name isn't pushed off it", contents(folder) == ["cat.txt": "cat.txt", "cat 2.txt": "dog.txt"])
        }
        inFolder(["cat.txt"]) { folder in
            rename(folder, [("cat.txt", "Cat")])
            check("a change of capitals only", contents(folder) == ["Cat.txt": "cat.txt"])
        }
        inFolder((0..<2000).map { String(format: "%04d.txt", $0) }) { folder in
            let began = Date()
            rename(folder, (0..<2000).map { (String(format: "%04d.txt", $0), String(format: "%04d", $0 + 1)) })
            let after = contents(folder)
            check("2,000 files shift by one quickly", after.count == 2000 && after["0001.txt"] == "0000.txt" && after["2000.txt"] == "1999.txt" && Date().timeIntervalSince(began) < 5)
        }

        print(failures == 0 ? "All checks passed." : "\(failures) check(s) failed.")
        exit(Int32(failures))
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
            // `--watch <dir> --rules '{"style":"hyphens","date":"start"}'`: the JSON right after a
            // folder gives that folder its own naming rules.
            if index + 3 < arguments.count, arguments[index + 2] == "--rules", let folder = watcher.folders.last,
               let rules = try? JSONDecoder().decode(FolderRules.self, from: Data(arguments[index + 3].utf8)) {
                watcher.setRules(folder.id, rules)
            }
        }
        if let tab = value(after: "--tab").flatMap(AppNavigation.Tab.init) { AppNavigation.shared.tab = tab }
        // `--edit-folder`: open the settings sheet of the last watched folder, for a snapshot.
        if arguments.contains("--edit-folder"), let folder = FolderWatcher.shared.folders.last {
            AppNavigation.shared.tab = .watch
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppNavigation.shared.folderBeingEdited = folder.id }
        }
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
        guard arguments.contains("--run") || arguments.contains("--then-clear") else { return }
        Task {
            let batch = BatchRenamer.shared
            await wait(until: { batch.phase == .ready })
            defer {
                if arguments.contains("--then-clear") {
                    writeSnapshot()
                    batch.clear()
                }
            }
            guard arguments.contains("--run") else { return }
            if arguments.contains("--include-named") {
                batch.includeAlreadyNamed()
                await wait(until: { batch.phase == .ready })
            }
            writeSnapshot()
            batch.start()
            await wait(until: { batch.phase != .working }, timeout: 600)
            writeSnapshot()
            if let place = value(after: "--uncheck").flatMap(Int.init), batch.items.indices.contains(place - 1) {
                batch.setIncluded(batch.items[place - 1].id, false)
                writeSnapshot()
            }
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
            lines.append("  [\(item.status)] \(item.subfolder.isEmpty ? "" : item.subfolder + "/")\(item.originalName) -> \(item.number.map { "#\($0) " } ?? "")\(item.proposedBase) | \(item.url.lastPathComponent)")
        }
        lines.append("left out: " + batch.leftOut.map { "\($0.name) [\($0.reason)]" }.joined(separator: "; "))
        lines.append("watched: " + watcher.folders.map { "\($0.path) enabled=\($0.isEnabled) sub=\($0.includeSubfolders) bookmark=\($0.bookmark != nil) rules=\($0.rules?.summary ?? "standard")" }.joined(separator: "; "))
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
        if let sheet = window.attachedSheet, let data = Self.viewImage(sheet, scale: 2) {
            try? data.write(to: directory.appendingPathComponent(name + "-sheet@2x.png"), options: .atomic)
        }
        if CommandLine.arguments.contains("--numbering-options") {
            let panel = numberingPanel ?? NSWindow(contentViewController: NSHostingController(rootView: NumberingOptions(numbering: Bindable(AppSettings.shared).numbering, separator: " ")))
            numberingPanel = panel
            panel.title = "Numbering"
            panel.orderFront(nil)
            if let data = Self.viewImage(panel, scale: 2) {
                try? data.write(to: directory.appendingPathComponent("numbering-options@2x.png"), options: .atomic)
            }
        }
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

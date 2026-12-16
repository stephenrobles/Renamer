import Foundation
import Observation

/// The user's choices, kept in UserDefaults.
@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()

    var style: NameStyle { didSet { defaults.set(style.rawValue, forKey: Keys.style) } }
    var length: NameLength { didSet { defaults.set(length.rawValue, forKey: Keys.length) } }
    var date: DatePlacement { didSet { defaults.set(date.rawValue, forKey: Keys.date) } }
    var dateFormat: DateFormat { didSet { defaults.set(dateFormat.rawValue, forKey: Keys.dateFormat) } }
    var customInstructions: String { didSet { defaults.set(customInstructions, forKey: Keys.instructions) } }
    var enabledKinds: Set<FileKind> { didSet { defaults.set(enabledKinds.map(\.rawValue).sorted(), forKey: Keys.kinds) } }

    /// Renaming a chosen folder: go into the folders inside it too.
    var includeSubfolders: Bool { didSet { defaults.set(includeSubfolders, forKey: Keys.subfolders) } }
    /// Renaming a chosen folder: number its files in sequence.
    var numbering: SequenceNumbering {
        didSet {
            defaults.set(numbering.isOn, forKey: Keys.numberFiles)
            defaults.set(numbering.first, forKey: Keys.numberFirst)
            defaults.set(numbering.digits, forKey: Keys.numberDigits)
            defaults.set(numbering.position.rawValue, forKey: Keys.numberPosition)
            defaults.set(numbering.order.rawValue, forKey: Keys.numberOrder)
        }
    }
    /// Show the suggested names and wait for a go-ahead before touching any file.
    var previewFirst: Bool { didSet { defaults.set(previewFirst, forKey: Keys.preview) } }
    /// Leave files alone that Renamer has named before.
    var skipAlreadyNamed: Bool { didSet { defaults.set(skipAlreadyNamed, forKey: Keys.skipNamed) } }
    var notifyOnRename: Bool { didSet { defaults.set(notifyOnRename, forKey: Keys.notify) } }
    /// Off means the app lives only in the menu bar (and in the Dock while its window is open).
    var showDockIcon: Bool { didSet { defaults.set(showDockIcon, forKey: Keys.dock) } }
    /// SF Symbol shown in the menu bar.
    var menuBarSymbol: String { didSet { defaults.set(menuBarSymbol, forKey: Keys.menuBarSymbol) } }
    /// Bookmark of the folder last chosen for renaming, so it is still there next launch.
    var lastFolderBookmark: Data? { didSet { defaults.set(lastFolderBookmark, forKey: Keys.lastFolder) } }

    /// What Rename Folder asks the model for.
    var namingOptions: NamingOptions {
        var options = standardRules.options
        options.isNumbered = numbering.isOn
        return options
    }

    /// The Naming pane's choices as one value: what Rename Folder uses, and every watched
    /// folder that has no rules of its own.
    var standardRules: FolderRules {
        get { FolderRules(style: style, length: length, date: date, dateFormat: dateFormat,
                           customInstructions: customInstructions, kinds: enabledKinds) }
        set {
            if style != newValue.style { style = newValue.style }
            if length != newValue.length { length = newValue.length }
            if date != newValue.date { date = newValue.date }
            if dateFormat != newValue.dateFormat { dateFormat = newValue.dateFormat }
            if customInstructions != newValue.customInstructions { customInstructions = newValue.customInstructions }
            if enabledKinds != newValue.kinds { enabledKinds = newValue.kinds }
        }
    }

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let style = "nameStyle"
        static let length = "nameLength"
        static let date = "datePlacement"
        static let dateFormat = "dateFormat"
        static let instructions = "customInstructions"
        static let kinds = "enabledKinds"
        static let subfolders = "includeSubfolders"
        static let numberFiles = "numberFiles"
        static let numberFirst = "numberFirst"
        static let numberDigits = "numberDigits"
        static let numberPosition = "numberPosition"
        static let numberOrder = "numberOrder"
        static let preview = "previewFirst"
        static let skipNamed = "skipAlreadyNamed"
        static let notify = "notifyOnRename"
        static let dock = "showDockIcon"
        static let menuBarSymbol = "menuBarSymbol"
        static let lastFolder = "lastFolderBookmark"
    }

    private init() {
        defaults.register(defaults: [Keys.preview: true, Keys.skipNamed: true, Keys.notify: true, Keys.dock: true,
                                      Keys.numberFirst: SequenceNumbering().first, Keys.numberDigits: SequenceNumbering().digits])
        style = defaults.string(forKey: Keys.style).flatMap(NameStyle.init) ?? .title
        length = defaults.string(forKey: Keys.length).flatMap(NameLength.init) ?? .medium
        date = defaults.string(forKey: Keys.date).flatMap(DatePlacement.init) ?? .none
        dateFormat = defaults.string(forKey: Keys.dateFormat).flatMap(DateFormat.init) ?? .iso
        customInstructions = defaults.string(forKey: Keys.instructions) ?? ""
        if let saved = defaults.stringArray(forKey: Keys.kinds) {
            enabledKinds = Set(saved.compactMap(FileKind.init))
        } else {
            enabledKinds = Set(FileKind.allCases)
        }
        includeSubfolders = defaults.bool(forKey: Keys.subfolders)
        let standard = SequenceNumbering()
        numbering = SequenceNumbering(
            isOn: defaults.bool(forKey: Keys.numberFiles),
            first: min(max(defaults.integer(forKey: Keys.numberFirst), SequenceNumbering.startRange.lowerBound), SequenceNumbering.startRange.upperBound),
            digits: min(max(defaults.integer(forKey: Keys.numberDigits), SequenceNumbering.digitRange.lowerBound), SequenceNumbering.digitRange.upperBound),
            position: defaults.string(forKey: Keys.numberPosition).flatMap(SequenceNumbering.Position.init) ?? standard.position,
            order: defaults.string(forKey: Keys.numberOrder).flatMap(SequenceNumbering.Order.init) ?? standard.order)
        previewFirst = defaults.bool(forKey: Keys.preview)
        skipAlreadyNamed = defaults.bool(forKey: Keys.skipNamed)
        notifyOnRename = defaults.bool(forKey: Keys.notify)
        showDockIcon = defaults.bool(forKey: Keys.dock)
        let symbol = defaults.string(forKey: Keys.menuBarSymbol)
        menuBarSymbol = symbol.flatMap { MenuBarIcon.all.contains($0) ? $0 : nil } ?? MenuBarIcon.standard
        lastFolderBookmark = defaults.data(forKey: Keys.lastFolder)
    }
}

/// The symbols offered for the menu bar item.
nonisolated enum MenuBarIcon {
    static let standard = "character.cursor.ibeam"
    static let all = [standard, "pencil.line", "tag", "wand.and.sparkles", "sparkles", "textformat", "doc.text.magnifyingglass", "folder.badge.gearshape"]

    static func name(_ symbol: String) -> String {
        switch symbol {
        case "character.cursor.ibeam": "Text cursor"
        case "pencil.line": "Pencil"
        case "tag": "Tag"
        case "wand.and.sparkles": "Magic wand"
        case "sparkles": "Sparkles"
        case "textformat": "Letters"
        case "doc.text.magnifyingglass": "Document"
        case "folder.badge.gearshape": "Folder"
        default: symbol
        }
    }
}

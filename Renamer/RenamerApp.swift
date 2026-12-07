import AppKit
import SwiftUI

@main
struct RenamerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    private let navigation = AppNavigation.shared
    private let updater = AppUpdater.shared

    init() {
        #if DEBUG
        DebugSupport.runSelfTestIfAsked()
        #endif
    }

    var body: some Scene {
        Window("Renamer", id: "main") {
            ContentView()
                .frame(minWidth: 580, minHeight: 460)
        }
        .defaultSize(width: 600, height: 660)
        // A folder dropped on the Dock icon while the window is closed needs the window back.
        .onChange(of: navigation.windowRequests) { _, _ in
            openWindow(id: "main")
        }
        .commands {
            CommandGroup(after: .appInfo) {
                if AppUpdater.isAvailable {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    navigation.tab = .settings
                    openWindow(id: "main")
                }
                .keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {
                Button("Choose Folder…") {
                    navigation.tab = .rename
                    openWindow(id: "main")
                    FolderPanel.chooseFolderToRename()
                }
                .keyboardShortcut("o")
            }
            CommandGroup(before: .toolbar) {
                ForEach(Array(AppNavigation.Tab.allCases.enumerated()), id: \.element) { index, tab in
                    Button(tab.title) {
                        navigation.tab = tab
                        openWindow(id: "main")
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
                Divider()
            }
        }

        // Always there, so the app can be reached while it watches folders with no window and,
        // if the user chooses, no Dock icon.
        MenuBarExtra {
            MenuBarMenu()
        } label: {
            Label("Renamer", systemImage: AppSettings.shared.menuBarSymbol)
                .labelStyle(.iconOnly)
        }
    }
}

/// The menu under the menu bar icon: what Renamer is doing, what it renamed last, and the way in.
struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow
    private var watcher: FolderWatcher { .shared }
    private var history: RenameHistory { .shared }
    private var updater: AppUpdater { .shared }

    var body: some View {
        Text(status)

        let recent = history.records.lazy.filter { !$0.isUndone }.prefix(5)
        if !recent.isEmpty {
            Divider()
            Text("Recently Renamed")
            ForEach(Array(recent)) { record in
                Button(record.newName) {
                    NSWorkspace.shared.activateFileViewerSelecting([record.currentURL])
                }
                .help("Was \(record.oldName). Click to show it in the Finder.")
            }
        }

        Divider()
        Button("Open Renamer") { show(nil) }
        Button("Rename a Folder…") {
            show(.rename)
            FolderPanel.chooseFolderToRename()
        }
        Button("Watch Folders…") { show(.watch) }
        Button("Settings…") { show(.settings) }
            .keyboardShortcut(",")

        Divider()
        if AppUpdater.isAvailable {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }
        Button("Quit Renamer") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var status: String {
        if watcher.isProcessing { return "Naming a file…" }
        let count = watcher.folders.filter(\.isEnabled).count
        switch count {
        case 0: return "Not watching any folders"
        case 1: return "Watching 1 folder"
        default: return "Watching \(count) folders"
        }
    }

    private func show(_ tab: AppNavigation.Tab?) {
        if let tab { AppNavigation.shared.tab = tab }
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// Which pane the window shows, shared so menu commands and the app delegate can switch it.
@MainActor @Observable
final class AppNavigation {
    static let shared = AppNavigation()

    enum Tab: String, CaseIterable, Identifiable {
        case rename
        case watch
        case naming
        case settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .rename: "Rename Folder"
            case .watch: "Watch Folders"
            case .naming: "Naming"
            case .settings: "Settings"
            }
        }
    }

    var tab: Tab = .rename
    /// The watched folder whose settings sheet is open, if any.
    var folderBeingEdited: UUID?
    /// Bumped to ask the scene to bring the window back.
    private(set) var windowRequests = 0

    func showWindow() { windowRequests += 1 }
}

/// The folder pickers, shared by the buttons and the menu command.
@MainActor
enum FolderPanel {
    static func chooseFolderToRename() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder. Renamer suggests a new name for each file in it, based on the file's contents."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        BatchRenamer.shared.choose(url)
    }

    static func addWatchedFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = "Choose folders to watch. Files that arrive in them are renamed automatically."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { FolderWatcher.shared.add(url) }
        if AppSettings.shared.notifyOnRename { Notifier.requestAuthorization() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        launchedAtLogin = LoginItem.launchEventIsLoginItem
        Notifier.install()
        // Opened at login with the Dock icon switched off: never show one, not even briefly.
        if launchedAtLogin, !AppSettings.shared.showDockIcon { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if LoginItem.launchEventIsLoginItem { launchedAtLogin = true }
        _ = AppUpdater.shared
        FolderWatcher.shared.activate()

        if launchedAtLogin {
            // Started by the system at login to watch folders: stay out of the way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                for window in NSApp.windows where window.isVisible && window.canBecomeMain { window.close() }
            }
        } else {
            BatchRenamer.shared.restoreLastFolder()
        }
        observeWindows()
        Self.observeDockPreference()
        applyLaunchArguments()
    }

    /// The menu bar icon is always there, so the app keeps running when its window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Dock icon

    /// The app shows in the Dock when the user wants it there, and while its window is open so
    /// the window behaves like any other app's; otherwise it lives only in the menu bar.
    private static func applyActivationPolicy(ignoring closing: NSWindow? = nil) {
        let hasWindow = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.canBecomeMain }
        let policy: NSApplication.ActivationPolicy = AppSettings.shared.showDockIcon || hasWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Coming back from menu-bar-only, the window would otherwise open behind other apps.
        if policy == .regular, hasWindow { NSApp.activate() }
    }

    private func observeWindows() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.applyActivationPolicy() }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated { Self.applyActivationPolicy(ignoring: closing) }
        }
    }

    private static func observeDockPreference() {
        withObservationTracking {
            _ = AppSettings.shared.showDockIcon
        } onChange: {
            Task { @MainActor in
                applyActivationPolicy()
                observeDockPreference()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        FolderWatcher.shared.saveKnownFiles()
    }

    /// Clicking the Dock icon while the app is running without a window brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { AppNavigation.shared.showWindow() }
        return true
    }

    /// A folder dropped on the Dock icon, or `open -a Renamer <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        var folders = urls.filter(\.hasDirectoryPath)
        #if DEBUG
        folders.removeAll { $0.path == DebugSupport.snapshotPath }
        #endif
        guard let folder = folders.first else { return }
        BatchRenamer.shared.choose(folder)
        AppNavigation.shared.tab = .rename
        AppNavigation.shared.showWindow()
    }

    /// Debug builds take launch flags for testing without clicking; see `DebugSupport`.
    private func applyLaunchArguments() {
        #if DEBUG
        // After the launch's open-document event, which is what admits the sandbox to the folders.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { DebugSupport.start() }
        #endif
    }
}

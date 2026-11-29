import AppKit
import SwiftUI

/// The folders Renamer watches, how it behaves in the background, and what it has renamed lately.
struct WatchFoldersView: View {
    @Bindable private var settings = AppSettings.shared
    private var watcher: FolderWatcher { .shared }
    private var history: RenameHistory { .shared }
    @State private var loginEnabled = false
    @State private var loginError: String?
    @State private var undoError: String?

    var body: some View {
        Form {
            Section {
                if watcher.folders.isEmpty {
                    Text("Add a folder, such as Downloads or where your screenshots go, and every file that arrives in it is renamed from its contents.")
                        .foregroundStyle(.secondary)
                }
                ForEach(watcher.folders) { folder in
                    folderRow(folder)
                }
                HStack {
                    Button("Add Folder…") { FolderPanel.addWatchedFolders() }
                    Spacer()
                    if watcher.isProcessing {
                        ProgressView().controlSize(.small)
                        Text("Naming…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Watched Folders")
            } footer: {
                Text("Files already in a folder when you add it are left alone. New arrivals are renamed once they have finished downloading or copying, and nothing is ever overwritten. Anything that arrives while Renamer isn't running is renamed the next time it opens.")
            }

            Section("In the Background") {
                Toggle("Open Renamer at login", isOn: Binding(get: { loginEnabled }, set: { setLogin($0) }))
                    .onAppear { loginEnabled = LoginItem.isEnabled }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Show a notification for each rename", isOn: $settings.notifyOnRename)
                    .onChange(of: settings.notifyOnRename) { _, on in
                        if on { Notifier.requestAuthorization() }
                    }
                Toggle("Show Renamer in the Dock", isOn: $settings.showDockIcon)
                Text("Renamer stays in the menu bar and keeps working after you close this window. At login it opens without a window. With the Dock icon off, it appears in the Dock only while this window is open.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !watcher.activity.isEmpty {
                Section("Recent Activity") {
                    ForEach(watcher.activity.prefix(12)) { entry in
                        activityRow(entry)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter(\.hasDirectoryPath)
            for folder in folders { watcher.add(folder) }
            if !folders.isEmpty, settings.notifyOnRename { Notifier.requestAuthorization() }
            return !folders.isEmpty
        }
        .alert("Couldn't Undo", isPresented: Binding(get: { undoError != nil }, set: { if !$0 { undoError = nil } })) {
            Button("OK") { undoError = nil }
        } message: {
            Text(undoError ?? "")
        }
    }

    private func folderRow(_ folder: WatchedFolder) -> some View {
        HStack(spacing: 10) {
            Toggle("Watch \(folder.displayName)", isOn: Binding(get: { folder.isEnabled }, set: { watcher.setEnabled(folder.id, $0) }))
                .labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.displayName)
                Text(folder.displayPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !folder.exists {
                    Label("Folder not found", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
            }
            Spacer()
            Toggle("Subfolders", isOn: Binding(get: { folder.includeSubfolders }, set: { watcher.setIncludeSubfolders(folder.id, $0) }))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help("Also rename files that arrive in folders inside this one")
            Button {
                watcher.remove(folder.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Stop watching this folder")
            .accessibilityLabel("Stop watching \(folder.displayName)")
        }
    }

    private func activityRow(_ entry: WatchActivity) -> some View {
        let record = history.record(entry.recordID)
        let isUndone = record?.isUndone == true
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            statusIcon(entry.status, isUndone: isUndone)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                if let newName = entry.newName, !isUndone {
                    Text(newName).lineLimit(1).truncationMode(.middle)
                    Text("Was \(entry.originalName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(entry.originalName).lineLimit(1).truncationMode(.middle)
                }
                Text(detail(entry, isUndone: isUndone))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if let record {
                if !record.isUndone {
                    Button("Undo") { undo(record) }
                        .controlSize(.small)
                }
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([record.currentURL]) }
                    .controlSize(.small)
            }
        }
    }

    private func statusIcon(_ status: WatchActivity.Status, isUndone: Bool) -> some View {
        Group {
            switch status {
            case .working: ProgressView().controlSize(.small)
            case .renamed:
                if isUndone {
                    Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.secondary)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
        }
    }

    private func detail(_ entry: WatchActivity, isUndone: Bool) -> String {
        let when = entry.date.formatted(.relative(presentation: .named))
        switch entry.status {
        case .working: return "Reading it in \(entry.folderName)…"
        case .renamed: return isUndone ? "Put back to its old name" : "In \(entry.folderName), \(when)"
        case .skipped(let reason): return "Left as it is. \(reason)"
        case .failed(let message): return message
        }
    }

    private func undo(_ record: RenameRecord) {
        do {
            try history.undo(record.id)
        } catch {
            undoError = error.localizedDescription
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            try LoginItem.setEnabled(on)
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        loginEnabled = LoginItem.isEnabled
    }
}

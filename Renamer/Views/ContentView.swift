import SwiftUI

struct ContentView: View {
    @Bindable private var navigation = AppNavigation.shared
    private var settings: AppSettings { .shared }

    var body: some View {
        VStack(spacing: 0) {
            ModelStatusBanner()
            switch navigation.tab {
            case .rename: RenameFolderView()
            case .watch: WatchFoldersView()
            case .naming: NamingView()
            case .settings: SettingsView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Pane", selection: $navigation.tab) {
                    ForEach(AppNavigation.Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        // The window title would crowd the pane picker out of a window this narrow.
        .toolbar(removing: .title)
        // Which files are listed depends on these, so list the folder again when they change.
        .onChange(of: settings.enabledKinds) { _, _ in refreshList() }
        .onChange(of: settings.skipAlreadyNamed) { _, _ in refreshList() }
        .onChange(of: settings.includeSubfolders) { _, _ in refreshList() }
        // The list is shown in the order it will be numbered.
        .onChange(of: settings.numbering.isOn) { _, _ in refreshList() }
        .onChange(of: settings.numbering.order) { _, _ in refreshList() }
    }

    private func refreshList() {
        let batch = BatchRenamer.shared
        // Not while results are on screen: relisting would throw away the chance to undo them.
        if batch.phase == .ready { batch.rescan() }
    }
}

/// Shown across the top when the on-device model can't be used, with what to do about it.
struct ModelStatusBanner: View {
    var body: some View {
        let status = NameGenerator.status
        if status != .ready {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: status == .preparing ? "arrow.down.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(status == .preparing ? Color.accentColor : Color.yellow)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title).fontWeight(.medium)
                    Text(status.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if status == .turnedOff {
                    Button("Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5))
            Divider()
        }
    }
}

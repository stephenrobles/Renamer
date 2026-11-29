import SwiftUI

/// How Renamer itself behaves: starting at login, the Dock icon, the menu bar icon, updates.
struct SettingsView: View {
    @Bindable private var settings = AppSettings.shared
    @Bindable private var updater = AppUpdater.shared
    @State private var loginEnabled = false
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open Renamer at login", isOn: Binding(get: { loginEnabled }, set: { setLogin($0) }))
                    .onAppear { loginEnabled = LoginItem.isEnabled }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Show Renamer in the Dock", isOn: $settings.showDockIcon)
            } header: {
                Text("General")
            } footer: {
                Text("At login Renamer opens without a window, ready to rename what arrives in your watched folders. With the Dock icon off it lives in the menu bar, and appears in the Dock only while this window is open.")
            }

            Section {
                LabeledContent("Icon") {
                    HStack(spacing: 6) {
                        ForEach(MenuBarIcon.all, id: \.self) { symbol in
                            MenuBarIconButton(symbol: symbol, isSelected: settings.menuBarSymbol == symbol) {
                                settings.menuBarSymbol = symbol
                            }
                        }
                    }
                }
            } header: {
                Text("Menu Bar")
            } footer: {
                Text("The menu bar icon shows what Renamer is doing and the last few renames, and opens this window.")
            }

            Section {
                if AppUpdater.isAvailable {
                    Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
                }
                LabeledContent("Version") {
                    HStack(spacing: 10) {
                        Text(version).foregroundStyle(.secondary).textSelection(.enabled)
                        if AppUpdater.isAvailable {
                            Button("Check for Updates…") { updater.checkForUpdates() }
                                .disabled(!updater.canCheckForUpdates)
                        }
                    }
                }
            } header: {
                Text(AppUpdater.isAvailable ? "Updates" : "About")
            }
        }
        .formStyle(.grouped)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(short) (\(build))"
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

/// One choice of menu bar icon: the symbol on a tile, outlined when it is the one in use.
private struct MenuBarIconButton: View {
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .frame(width: 34, height: 28)
                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
                }
                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(MenuBarIcon.name(symbol))
        .accessibilityLabel(MenuBarIcon.name(symbol))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

import SwiftUI

/// The app-wide naming rules: how names are written and which files get them. Used by Rename
/// Folder, and by every watched folder that has no rules of its own.
struct NamingView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            NamingRulesEditor(rules: $settings.standardRules)
            Section {
                Toggle("Skip files Renamer has already named", isOn: $settings.skipAlreadyNamed)
            } footer: {
                Text("These choices apply to Rename Folder and to watched folders. A watched folder can have its own instead: click the sliders button next to it in Watch Folders. Files are read and named on this Mac by Apple Intelligence; nothing leaves it.")
            }
        }
        .formStyle(.grouped)
    }
}

/// The controls for one set of naming rules, as form sections. The Naming pane shows them for
/// the app-wide rules and a watched folder's sheet for that folder's own.
struct NamingRulesEditor: View {
    @Binding var rules: FolderRules

    var body: some View {
        Section {
            Picker("Style", selection: $rules.style) {
                ForEach(NameStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            Picker("Length", selection: $rules.length) {
                ForEach(NameLength.allCases) { length in
                    Text(length.label).tag(length)
                }
            }
            .pickerStyle(.segmented)
            Picker("Date", selection: $rules.date) {
                ForEach(DatePlacement.allCases) { placement in
                    Text(placement.label).tag(placement)
                }
            }
            if rules.date != .none {
                Picker("Date Format", selection: $rules.dateFormat) {
                    ForEach(DateFormat.allCases) { format in
                        Text("\(format.label)  (\(NameFormatter.dateStamp(Date(), format: format)))").tag(format)
                    }
                }
            }
            LabeledContent("Example") {
                Text(example)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Names")
        } footer: {
            Text(rules.date == .none
                 ? "About \(rules.length.maxWords) words at most. The file extension is always kept."
                 : "About \(rules.length.maxWords) words at most, plus the date the photo was taken or the file was created. The file extension is always kept.")
        }

        Section {
            TextField("Instructions", text: $rules.customInstructions,
                      prompt: Text("Optional. For example: Start invoices and receipts with the company name."),
                      axis: .vertical)
                .lineLimit(3...12)
                .labelsHidden()
        } header: {
            Text("Your Instructions")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Passed to the model along with every file. It sees one file at a time, so it can't count: for 001, 002, 003, turn on Number files in sequence in Rename Folder.")
                if let instructionsNote {
                    Text(instructionsNote.text)
                        .foregroundStyle(instructionsNote.isCut ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .monospacedDigit()
                }
            }
        }

        Section {
            ForEach(FileKind.allCases) { kind in
                Toggle(isOn: binding(for: kind)) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.label)
                            Text(kind.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: kind.symbol)
                            .frame(width: 22)
                    }
                }
            }
        } header: {
            Text("Files to Rename")
        } footer: {
            Text("Other kinds of file, such as apps, archives and source code, are never renamed.")
        }
    }

    /// How much of the allowance is used, and a plain warning once the end is being left out.
    private var instructionsNote: (text: String, isCut: Bool)? {
        let count = rules.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).count
        let limit = NameGenerator.instructionsLimit
        if count > limit {
            return ("Too long: the last \((count - limit).formatted()) characters are left out. Keep it under \(limit.formatted()).", true)
        }
        return count == 0 ? nil : ("\(count.formatted()) of \(limit.formatted()) characters", false)
    }

    private var example: String {
        let base = NameFormatter.baseName(from: "Water heater replacement invoice from Acme Plumbing for the Reyes house",
                                          fileExtension: "pdf", options: rules.options, date: Date()) ?? ""
        return base + ".pdf"
    }

    private func binding(for kind: FileKind) -> Binding<Bool> {
        Binding(get: { rules.kinds.contains(kind) },
                set: { on in
                    if on { rules.kinds.insert(kind) } else { rules.kinds.remove(kind) }
                })
    }
}

/// One watched folder's settings: whether it follows the Naming pane or has rules of its own.
struct FolderRulesSheet: View {
    let folderID: UUID
    @Environment(\.dismiss) private var dismiss
    private var watcher: FolderWatcher { .shared }

    var body: some View {
        let folder = watcher.folders.first { $0.id == folderID }
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Naming", selection: usesOwnRules) {
                        Text("Same as the Naming pane").tag(false)
                        Text("Its own").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    Toggle("Include subfolders", isOn: Binding(get: { folder?.includeSubfolders ?? false },
                                                               set: { watcher.setIncludeSubfolders(folderID, $0) }))
                } header: {
                    Text(folder.map { "“\($0.displayName)”" } ?? "Folder")
                } footer: {
                    Text(folder?.rules == nil
                         ? "Files that arrive here are named by the choices in the Naming pane, and follow them when they change."
                         : "Files that arrive here are named by the choices below, whatever the Naming pane says. Files already renamed are not touched.")
                }
                if folder?.rules != nil {
                    NamingRulesEditor(rules: ownRules)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: folder?.rules == nil ? 250 : 620)
    }

    private var usesOwnRules: Binding<Bool> {
        Binding(get: { watcher.folders.first { $0.id == folderID }?.rules != nil },
                set: { own in
                    // Its own rules start out as a copy of the app-wide ones, ready to adjust.
                    watcher.setRules(folderID, own ? AppSettings.shared.standardRules : nil)
                })
    }

    private var ownRules: Binding<FolderRules> {
        Binding(get: { watcher.rules(for: folderID) },
                set: { watcher.setRules(folderID, $0) })
    }
}

import SwiftUI

/// How names are written and which files get them. Applies to both renaming a folder and watched folders.
struct NamingView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Picker("Style", selection: $settings.style) {
                    ForEach(NameStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                Picker("Length", selection: $settings.length) {
                    ForEach(NameLength.allCases) { length in
                        Text(length.label).tag(length)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Date", selection: $settings.date) {
                    ForEach(DatePlacement.allCases) { placement in
                        Text(placement.label).tag(placement)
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
                Text(settings.date == .none
                     ? "About \(settings.length.maxWords) words at most. The file extension is always kept."
                     : "About \(settings.length.maxWords) words at most, plus the date the photo was taken or the file was created. The file extension is always kept.")
            }

            Section {
                TextField("Instructions", text: $settings.customInstructions,
                          prompt: Text("Optional. For example: Start invoices and receipts with the company name."),
                          axis: .vertical)
                    .lineLimit(3...6)
                    .labelsHidden()
            } header: {
                Text("Your Instructions")
            } footer: {
                Text("Passed to the model along with every file.")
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
                Toggle("Skip files Renamer has already named", isOn: $settings.skipAlreadyNamed)
            } header: {
                Text("Files to Rename")
            } footer: {
                Text("Other kinds of file, such as apps, archives and source code, are never renamed. Files are read and named on this Mac by Apple Intelligence; nothing leaves it.")
            }
        }
        .formStyle(.grouped)
    }

    private var example: String {
        let options = settings.namingOptions
        let base = NameFormatter.baseName(from: "Water heater replacement invoice from Acme Plumbing for the Reyes house",
                                          fileExtension: "pdf", options: options, date: Date()) ?? ""
        return base + ".pdf"
    }

    private func binding(for kind: FileKind) -> Binding<Bool> {
        Binding(get: { settings.enabledKinds.contains(kind) },
                set: { on in
                    if on { settings.enabledKinds.insert(kind) } else { settings.enabledKinds.remove(kind) }
                })
    }
}

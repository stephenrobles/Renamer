import AppKit
import SwiftUI

/// Choose a folder, look over the suggested names, rename.
struct RenameFolderView: View {
    @Bindable private var batch = BatchRenamer.shared
    @Bindable private var settings = AppSettings.shared
    @State private var isDropTargeted = false
    @State private var isConfirmingRename = false
    @State private var isShowingLeftOut = false
    @State private var isShowingNumbering = false

    var body: some View {
        Group {
            if let folder = batch.folder {
                VStack(spacing: 0) {
                    Form {
                        Section {
                            folderRow(folder)
                            Toggle("Include subfolders", isOn: $settings.includeSubfolders)
                                .disabled(batch.phase != .ready)
                            Toggle("Preview names before renaming", isOn: $settings.previewFirst)
                                .disabled(batch.phase != .ready)
                            numberingRow
                                .disabled(batch.phase != .ready)
                        }
                    }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    .fixedSize(horizontal: false, vertical: true)

                    fileList
                    Divider()
                    bottomBar
                }
            } else {
                emptyState
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard batch.phase != .working, let folder = urls.first(where: { $0.hasDirectoryPath }) else { return false }
            batch.choose(folder)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .confirmationDialog(confirmationTitle, isPresented: $isConfirmingRename) {
            Button("Rename") { batch.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each file gets a new name based on its contents, straight away. You can undo it afterwards.")
        }
        .alert("Couldn't Finish", isPresented: Binding(get: { batch.errorMessage != nil }, set: { if !$0 { batch.errorMessage = nil } })) {
            Button("OK") { batch.errorMessage = nil }
        } message: {
            Text(batch.errorMessage ?? "")
        }
    }

    private var confirmationTitle: String {
        "Rename \(fileCount(batch.items.count)) in “\(batch.folder.map { FileManager.default.displayName(atPath: $0.path) } ?? "")”?"
    }

    // MARK: - Pieces

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Rename a Folder", systemImage: "folder")
        } description: {
            Text("Choose a folder and every file in it gets a name based on what's inside it. Drop a folder here, or choose one.")
        } actions: {
            Button("Choose Folder…") { FolderPanel.chooseFolderToRename() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folderRow(_ folder: URL) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(FileManager.default.displayName(atPath: folder.path))
                Text(PathDisplay.abbreviated(folder.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Clear") { batch.clear() }
                .disabled(batch.phase == .working)
                .help("Close this folder. The files in it stay as they are.")
            Button("Choose…") { FolderPanel.chooseFolderToRename() }
                .disabled(batch.phase == .working)
        }
    }

    private var numberingRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Number files in sequence")
                if settings.numbering.isOn {
                    Text(numberingSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if settings.numbering.isOn {
                Button { isShowingNumbering = true } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help("Choose how files are numbered")
                    .accessibilityLabel("Numbering options")
                    .popover(isPresented: $isShowingNumbering, arrowEdge: .bottom) {
                        NumberingOptions(numbering: $settings.numbering, separator: settings.style.separator)
                    }
            }
            Toggle("Number files in sequence", isOn: $settings.numbering.isOn)
                .labelsHidden()
        }
    }

    private var numberingSummary: String {
        let numbering = settings.numbering
        let place = numbering.position.label.lowercased()
        return "\(numbering.text(for: numbering.first)), \(numbering.text(for: numbering.first + 1))… \(place), by \(numbering.order.label.lowercased())"
            + (settings.includeSubfolders ? ", counted separately in each folder" : "")
    }

    @ViewBuilder
    private var fileList: some View {
        if batch.phase == .scanning {
            ProgressView("Looking through the folder…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if batch.items.isEmpty {
            ContentUnavailableView {
                Label("Nothing to Rename", systemImage: "tray")
            } description: {
                Text(emptyFolderExplanation)
            } actions: {
                if batch.alreadyNamedCount > 0 {
                    Button(batch.alreadyNamedCount == 1 ? "Include It" : "Include Them") { batch.includeAlreadyNamed() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach($batch.items) { $item in
                    BatchItemRow(item: $item, numbering: batch.numbering, separator: settings.style.separator) {
                        batch.setIncluded(item.id, $0)
                    }
                }
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds()
        }
    }

    private var emptyFolderExplanation: String {
        var reasons: [String] = []
        if batch.alreadyNamedCount > 0 { reasons.append("\(fileCount(batch.alreadyNamedCount)) already named by Renamer") }
        if batch.unsupportedCount > 0 { reasons.append("\(fileCount(batch.unsupportedCount)) of a kind Renamer doesn't read or that is switched off in Naming") }
        if reasons.isEmpty {
            return settings.includeSubfolders ? "There are no files in this folder." : "There are no files directly in this folder. Turn on Include subfolders to go deeper."
        }
        return "Left out: " + reasons.joined(separator: ", ") + "."
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            switch batch.phase {
            case .empty, .scanning:
                Spacer()
            case .ready:
                Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if batch.alreadyNamedCount > 0, !batch.items.isEmpty {
                    Button(batch.alreadyNamedCount == 1 ? "Include It" : "Include Them") { batch.includeAlreadyNamed() }
                        .buttonStyle(.link)
                        .font(.callout)
                        .help("Also list the files Renamer has named before, just this once")
                }
                if batch.unsupportedCount > 0 {
                    Button("\(batch.unsupportedCount) not read") { isShowingLeftOut = true }
                        .buttonStyle(.link)
                        .font(.callout)
                        .help("Show the files Renamer is leaving alone, and why")
                        .popover(isPresented: $isShowingLeftOut, arrowEdge: .top) { LeftOutList(files: batch.leftOut, total: batch.unsupportedCount) }
                }
                Spacer()
                Button(settings.previewFirst ? "Suggest Names" : "Rename \(fileCount(batch.items.count))") {
                    if settings.previewFirst { batch.start() } else { isConfirmingRename = true }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(batch.items.isEmpty || NameGenerator.status != .ready)
            case .working:
                ProgressView(value: Double(batch.completedCount), total: Double(max(batch.items.count, 1)))
                    .frame(maxWidth: 160)
                Text("\(batch.isApplying ? "Renaming" : "Naming") \(min(batch.completedCount + 1, batch.items.count)) of \(batch.items.count)…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Stop") { batch.cancel() }
            case .review:
                Text("Uncheck anything to leave as it is, or edit a name.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Start Over") { batch.rescan() }
                Button("Rename \(fileCount(batch.selectedCount))") { batch.applyReviewed() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(batch.selectedCount == 0)
            case .finished:
                Text(finishedSummary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if batch.canUndo {
                    Button("Undo") { batch.undoAll() }
                }
                Button("Done") { batch.finish() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }

    private var summary: String {
        var parts = [fileCount(batch.items.count) + " to rename"]
        if batch.alreadyNamedCount > 0 { parts.append("\(batch.alreadyNamedCount) already named") }
        return parts.joined(separator: " · ")
    }

    private var finishedSummary: String {
        let renamed = batch.renamedCount
        let undone = batch.items.filter { $0.status == .undone }.count
        let failed = batch.items.filter { if case .failed = $0.status { true } else { false } }.count
        var parts: [String] = []
        if renamed > 0 || undone == 0 { parts.append("Renamed \(fileCount(renamed))") }
        if undone > 0 { parts.append("\(fileCount(undone)) put back") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: " · ")
    }

    private func fileCount(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count) files"
    }
}

/// How the sequence numbers are written and what order they follow.
struct NumberingOptions: View {
    @Binding var numbering: SequenceNumbering
    let separator: String

    var body: some View {
        Form {
            TextField("Start at", value: first, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing)
            Stepper("Digits: \(numbering.digits)", value: $numbering.digits, in: SequenceNumbering.digitRange)
            Picker("Position", selection: $numbering.position) {
                ForEach(SequenceNumbering.Position.allCases) { Text($0.label).tag($0) }
            }
            Picker("Order", selection: $numbering.order) {
                ForEach(SequenceNumbering.Order.allCases) { Text($0.label).tag($0) }
            }
            LabeledContent("Example") {
                Text(numbering.apply(numbering.first, to: ["Harbor", "at", "Dusk"].joined(separator: separator), separator: separator) + ".jpg")
                    .foregroundStyle(.secondary)
            }
            if numbering.order == .taken {
                Text("Files with no date taken go by the date they were created.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.columns)
        .padding(16)
        .frame(width: 320)
    }

    private var first: Binding<Int> {
        Binding(get: { numbering.first },
                set: { numbering.first = min(max($0, SequenceNumbering.startRange.lowerBound), SequenceNumbering.startRange.upperBound) })
    }
}

/// The files in the folder that are not offered for renaming, each with the reason.
private struct LeftOutList: View {
    let files: [BatchRenamer.LeftOut]
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Left as they are").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(files) { file in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.subfolder.isEmpty ? file.name : file.subfolder + "/" + file.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(reason(file.reason))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if total > files.count {
                        Text("and \(total - files.count) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 340)
    }

    private func reason(_ reason: BatchRenamer.LeftOut.Reason) -> String {
        switch reason {
        case .switchedOff(let kind): "Switched off in Naming: \(kind.label)."
        case .unknownKind: "Not a kind of file Renamer reads."
        }
    }
}

/// One file: what it was called, and what it will be or now is called.
private struct BatchItemRow: View {
    @Binding var item: BatchRenamer.Item
    let numbering: SequenceNumbering
    let separator: String
    let setIncluded: (Bool) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            leading
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.originalName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(hasNewName ? .secondary : .primary)
                detail
                if !item.subfolder.isEmpty {
                    Label(item.subfolder, systemImage: "folder")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
            if item.status == .renamed || item.status == .undone {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
            }
        }
        .padding(.vertical, 3)
    }

    private var hasNewName: Bool {
        item.status == .proposed || item.status == .renamed
    }

    @ViewBuilder
    private var leading: some View {
        switch item.status {
        case .waiting:
            Image(systemName: item.kind.symbol).foregroundStyle(.secondary)
        case .working:
            ProgressView().controlSize(.small)
        case .proposed:
            Toggle("Rename \(item.originalName)", isOn: Binding(get: { item.isIncluded }, set: setIncluded))
                .labelsHidden()
                .toggleStyle(.checkbox)
        case .renamed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .unchanged:
            Image(systemName: "equal.circle").foregroundStyle(.secondary)
        case .undone:
            Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.secondary)
        case .skipped:
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch item.status {
        case .proposed:
            HStack(spacing: 4) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).font(.caption)
                if let number = item.number, numbering.position == .start {
                    Text(numbering.text(for: number) + separator).monospacedDigit().foregroundStyle(.secondary)
                }
                TextField("New name", text: $item.proposedBase)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!item.isIncluded)
                if let number = item.number, numbering.position == .end {
                    Text(separator + numbering.text(for: number)).monospacedDigit().foregroundStyle(.secondary)
                }
                if !item.fileExtension.isEmpty {
                    Text("." + item.fileExtension).foregroundStyle(.secondary)
                }
            }
        case .renamed:
            HStack(spacing: 4) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).font(.caption)
                Text(item.url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        case .unchanged:
            Text("Kept its name").font(.caption).foregroundStyle(.secondary)
        case .undone:
            Text("Put back").font(.caption).foregroundStyle(.secondary)
        case .skipped(let reason), .failed(let reason):
            Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        case .waiting, .working:
            EmptyView()
        }
    }
}

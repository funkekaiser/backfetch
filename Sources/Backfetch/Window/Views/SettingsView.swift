import BackfetchCore
import SwiftUI

/// The settings window.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    var app: AppModel
    /// The settings of the second place, for which there may be none yet.
    var second: SettingsModel?
    var changePlace: (Place) -> Void
    var height = 610.0
    @State private var selected: Set<String> = []
    @State private var isShowingNeverBackedUp = false

    var body: some View {
        VStack(spacing: 0) {
            // Above the form, where it is visible however far that is scrolled.
            if let problem = model.problem, !model.isEnteringKeys, model.newSizeLimit == nil {
                ProblemText(problem).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 14)
            }
            if model.isAskingForFolders {
                HStack {
                    Text("Please answer the questions of macOS about your folders.")
                    Spacer()
                    ProgressView().controlSize(.small).accessibilityLabel("Please wait")
                    Button("Cancel", action: model.stopAsking)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
            }
            form.disabled(model.isBusy)
        }
        .frame(width: 540, height: height)
        .inWindowFrame(title: AppWindow.settings.title)
        // SwiftUI can run this again while the window is open, and that would remove a problem from it.
        .task { if model.settings == nil { await model.load() } }
        .sheet(isPresented: $isShowingNeverBackedUp) {
            NeverBackedUpView(model: model) { isShowingNeverBackedUp = false }
        }
        .sheet(
            isPresented: Binding(get: { model.sheet != nil }, set: { if !$0 { model.hideSheet() } })
        ) {
            if let sheet = model.sheet { RecoverySheetView(model: model, sheet: sheet) }
        }
        .sheet(
            isPresented: Binding(
                get: { model.isEnteringKeys }, set: { if !$0 { model.forgetKeys() } })
        ) {
            KeysView(model: model)
        }
        .sheet(
            isPresented: Binding(
                get: { model.newSizeLimit != nil }, set: { if !$0 { model.closeSizeLimit() } })
        ) {
            SizeLimitView(model: model)
        }
    }

    private var form: some View {
        Form {
            Section("What is backed up") {
                Picker(
                    "Back up",
                    selection: Binding(
                        get: { model.scope }, set: { new in Task { await model.setScope(new) } })
                ) {
                    ForEach(Selection.Scope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(model.scope.explanation).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.scope == .everything {
                    LabeledContent("Full Disk Access") {
                        Button("Open System Settings", action: model.mac.openFullDiskAccess)
                    }
                }
            }
            Section {
                list
            } header: {
                Text("Leave out")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        "What is in this list is not backed up. A change counts from the next backup on. Older backups keep what is in them."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Button("What is never backed up?") { isShowingNeverBackedUp = true }
                        .buttonStyle(.link).foregroundStyle(Palette.accent)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("Backups") {
                LabeledContent("Backups go to") {
                    HStack {
                        Text(destination).multilineTextAlignment(.trailing).textSelection(.enabled)
                        Button("Change…") { changePlace(.first) }
                            .accessibilityLabel("Change where the backups go")
                    }
                }
                if model.needsSizeLimit { sizeLimit }
                LabeledContent("Recovery sheet") {
                    Button("Show or Print…") { Task { await model.showSheet() } }
                }
                LabeledContent {
                    Button("Enter Again…") { model.isEnteringKeys = true }
                } label: {
                    Text("Recovery key")
                    Text("Only needed if Backfetch says that it cannot read the key.")
                }
            }
            Section {
                Toggle(
                    isOn: Binding(
                        get: { model.opensAtLogin },
                        set: { new in Task { await model.setOpensAtLogin(new) } })
                ) {
                    Text("Open at login")
                    Text("So that Backfetch can warn you. Backups also run without it.")
                }
                .disabled(app.isTurnedOff)
            }
            TurnOffSection(app: app)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var sizeLimit: some View {
        LabeledContent {
            HStack {
                if let limit = model.sizeLimit {
                    Text("\(limit / 1_000_000_000) GB")
                }
                Button(model.sizeLimit == nil ? "Set…" : "Change…", action: model.editSizeLimit)
                    .accessibilityLabel("Change how much space the backups may use")
            }
        } label: {
            Text("Size limit")
            if model.sizeLimit != nil {
                Text("When it is reached, the oldest backups are removed.")
            }
        }
        if model.sizeLimit == nil {
            ProblemText("No limit is set, so the backups can fill up all of the storage.")
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            List(model.leftOut, id: \.self, selection: $selected) { path in
                Label(model.mac.short(path), systemImage: "folder.badge.minus")
                    .lineLimit(1).truncationMode(.middle)
            }
            .listStyle(.plain)
            .frame(height: 130)
            .overlay {
                if model.leftOut.isEmpty {
                    Text("Nothing is left out. Drop a folder here, or click +.")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("Files and folders that are left out")
            Divider()
            HStack(spacing: 4) {
                Button {
                    Task { await model.pickItemsToLeaveOut() }
                } label: {
                    symbol("plus")
                }
                .accessibilityLabel("Leave out a file or folder")
                .help("Leave out a file or folder")
                Button {
                    let paths = selected
                    selected = []
                    Task { await model.include(paths) }
                } label: {
                    symbol("minus")
                }
                .disabled(selected.isEmpty)
                .accessibilityLabel("Back up the selected ones again")
                .help("Back up the selected ones again")
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(.top, 8)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            Task { await model.leaveOut(files) }
            return !files.isEmpty
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).frame(width: 24, height: 20).contentShape(Rectangle())
    }

    private var destination: String {
        switch model.settings?.destination {
        case nil: "–"
        case .folder(let folder):
            folder.path.isEmpty ? "A disk" : "The folder “\(folder.path)” on a disk"
        case .sftp(let server): "\(server.host), folder “\(server.path)”"
        case .s3(let storage): "\(storage.endpoint), bucket “\(storage.bucket)”"
        }
    }
}

extension Selection.Scope {
    /// As the user sees it.
    var title: String {
        switch self {
        case .myFiles: "My files"
        case .everything: "Everything"
        }
    }

    /// What is in it.
    var explanation: String {
        switch self {
        case .myFiles:
            """
            Your whole home folder: Desktop, Documents, Pictures, all of iCloud Drive and more. Not included \
            are Mail, Messages, Safari and other data that apps keep for themselves.
            """
        case .everything:
            """
            Your whole home folder, also with Mail, Messages, Safari and the data of all apps. For this, macOS \
            wants you to give Backfetch “Full Disk Access”.
            """
        }
    }
}

/// The built-in exclusions and the gaps.
struct NeverBackedUpView: View {
    var model: SettingsModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What is never backed up?").textStyle(.title).accessibilityAddTraits(.isHeader)
                .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Not possible yet").textStyle(.smallTitle)
                    Point("externaldrive", "Other disks, and folders outside your home folder.")
                    Point(
                        "photo", "Photos that are only in iCloud. Photos on this Mac are backed up."
                    )
                    if model.scope != .everything {
                        Point(
                            "envelope",
                            "Mail, Messages, Safari and other data that apps keep in the Library folder."
                        )
                    }
                    Text("Left out on purpose").textStyle(.smallTitle).padding(.top, 6)
                    ForEach(model.builtIn, id: \.reason) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.reason).fixedSize(horizontal: false, vertical: true)
                            Text(group.paths.joined(separator: "\n")).font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done", action: close).isDefaultButton()
            }
            .padding(14)
        }
        .frame(width: 500, height: 540)
        .tint(Palette.accent.color)
    }
}

/// The recovery sheet, after setup.
struct RecoverySheetView: View {
    var model: SettingsModel
    var sheet: RecoverySheet

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Recovery sheet").textStyle(.title).accessibilityAddTraits(.isHeader)
            SheetCard(sheet: sheet)
            Text(
                "Keep this somewhere other than on this Mac. The printed sheet also says how to get your files back without Backfetch."
            )
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Print…", action: model.printSheet)
                Spacer()
                Button("Done", action: model.hideSheet).isDefaultButton()
            }
        }
        .dialog(width: 540)
    }
}

/// Typing in the keys again.
struct KeysView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter the recovery key again").textStyle(.title).accessibilityAddTraits(.isHeader)
            Text(
                "macOS sometimes no longer lets Backfetch read the key, for example after an update. Your backups are still there. The key is on your recovery sheet."
            )
            .fixedSize(horizontal: false, vertical: true)
            TextField("Recovery key", text: $model.typedKey, prompt: Text("Recovery key"))
                .font(.body.monospaced())
            if model.needsS3Keys {
                TextField(
                    "Access key", text: $model.s3KeyID, prompt: Text("Access key of the storage"))
                SecureField(
                    "Secret key", text: $model.s3Secret, prompt: Text("Secret key of the storage"))
            }
            if let problem = model.problem { ProblemText(problem) }
            HStack {
                Spacer()
                if model.isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Trying the key")
                }
                Button("Cancel", action: model.forgetKeys).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await model.saveKeys() } }
                    .isDefaultButton().disabled(!model.canSaveKeys)
            }
        }
        .textFieldStyle(.roundedBorder).labelsHidden()
        .dialog(width: 540)
    }
}

import BackfetchCore
import SwiftUI

/// The setup window: one step at a time.
struct SetupView: View {
    @Bindable var model: SetupModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    step
                    if let problem = model.problem { ProblemText(problem) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            Divider()
            footer
        }
        .frame(width: 580, height: 580)
        .tint(Palette.plum)
    }

    private var header: some View {
        HStack(spacing: 16) {
            AppIcon(size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.heading).accessibilityAddTraits(.isHeader)
                if model.opensExisting {
                    Text("Restore from an existing backup").foregroundStyle(.secondary)
                } else if model.step != .done {
                    let number = model.steps.firstIndex(of: model.step) ?? 0
                    Text("Step \(number + 1) of \(model.steps.count - 1)")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
        .background(Palette.band)
    }

    private var title: LocalizedStringKey {
        switch model.step {
        case .destination:
            model.opensExisting ? "Where is your backup?" : "Where should your backups go?"
        case .files: "What should be backed up?"
        case .folders: "Let Backfetch open your folders"
        case .space: "How much space may the backups use?"
        case .sheet: "Print your recovery sheet"
        case .check: "Do you have the sheet?"
        case .done:
            model.problem == nil ? "Your first backup is starting" : "Backfetch is set up"
        }
    }

    @ViewBuilder private var step: some View {
        switch model.step {
        case .destination: DestinationStep(model: model)
        case .files: FilesStep(model: model)
        case .folders: FoldersStep(model: model)
        case .space:
            SizeLimitFields(form: $model.sizeLimit, isMeasuring: model.isMeasuring) {
                model.start { await $0.suggestSizeLimit() }
            }
            Point("gearshape", "You can change this later, in Settings.")
        case .sheet: SheetStep(model: model)
        case .check: CheckStep(model: model)
        case .done: if model.problem == nil { DoneStep() }
        }
    }

    private var footer: some View {
        HStack {
            if model.canGoBack {
                Button("Back") { model.start { await $0.back() } }
            } else if model.step == .destination && !model.isBusy {
                Button("Restore from an Existing Backup…") { model.chooseExisting(true) }
            }
            Spacer()
            if model.isBusy {
                ProgressView().controlSize(.small).accessibilityLabel("Please wait")
            }
            if model.canStop {
                Button("Cancel", action: model.stop).keyboardShortcut(.cancelAction)
            }
            if model.step == .done {
                Button("Done", action: close).isDefaultButton()
            } else {
                Button(continueTitle) {
                    model.start { await $0.next() }
                }
                .isDefaultButton()
                .disabled(!model.canContinue)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private var continueTitle: LocalizedStringKey {
        if model.opensExisting { return "Open Backup" }
        return model.step == .check ? "Start First Backup" : "Continue"
    }
}

private struct DestinationStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        Picker("Backups go to", selection: $model.kind) {
            Text("Disk").tag(SetupModel.Kind.disk)
            Text("Server (SFTP)").tag(SetupModel.Kind.server)
            Text("Cloud storage (S3)").tag(SetupModel.Kind.s3)
        }
        .pickerStyle(.segmented).labelsHidden()
        .disabled(model.isBusy)
        Group {
            switch model.kind {
            case .disk: disk
            case .server: server
            case .s3: s3
            }
            if model.opensExisting {
                key
            } else if model.isChange {
                Point(
                    "clock.arrow.circlepath",
                    "Backfetch begins with new backups there. Those you have stay where they are. To get files back from them, click “Restore from an Existing Backup”."
                )
            }
        }
        .disabled(model.isBusy)
    }

    @ViewBuilder private var key: some View {
        Grid(alignment: .leadingFirstTextBaseline) {
            GridRow {
                Text("Recovery key").accessibilityHidden(true)
                TextField(
                    "Recovery key", text: $model.typedKey, prompt: Text("From your recovery sheet")
                )
                .labelsHidden().textFieldStyle(.roundedBorder).font(.body.monospaced())
            }
        }
        Point("lock", "Backfetch does not save the key, and changes nothing in this backup.")
        Point("folder", "Your files come back into a new folder. Nothing is overwritten.")
    }

    @ViewBuilder private var disk: some View {
        Text(
            model.opensExisting
                ? "Connect the disk with your backup, and choose the backup folder on it. Its name is “Backfetch”, unless you chose another one."
                : "Choose a disk that you connect to this Mac, for example with USB. Backfetch makes a folder of its own on it."
        )
        .fixedSize(horizontal: false, vertical: true)
        GroupBox {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive").font(.title2).foregroundStyle(Palette.plumText)
                    .accessibilityHidden(true)
                if let place = model.place {
                    Text(
                        model.short(
                            (place.path(percentEncoded: false) as NSString).standardizingPath)
                    )
                    .lineLimit(2).truncationMode(.middle)
                } else {
                    Text(model.opensExisting ? "No folder chosen yet" : "No disk chosen yet")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(
                    model.opensExisting ? "Choose Folder…" : "Choose Disk…",
                    action: model.pickFolder)
            }
            .padding(8)
        }
        if !model.opensExisting {
            if model.place != nil {
                Grid(alignment: .leadingFirstTextBaseline) {
                    field("Name of the folder", "Backfetch", $model.folderName)
                }
            }
            Point(
                "lock",
                "Your backups are encrypted. Nobody can read them without your recovery key.")
            Point("folder", "Other files on the disk are not touched.")
        }
    }

    @ViewBuilder private var server: some View {
        Text(
            model.opensExisting
                ? "These details are on your recovery sheet."
                : "Your server or storage provider tells you these details.")
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 10) {
            field("Server", "backup.example.com", $model.server.host)
            field("Port", "22", $model.server.port)
            field("User name", "", $model.server.user)
            field("Folder", "backups/mac", $model.server.path)
        }
        if let keys = model.sshKeys {
            Text(
                "1. Add this line to the file “authorized_keys” on the server, or paste it on your provider’s page for SSH keys:"
            )
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top) {
                Text(keys.ours).font(.callout.monospaced()).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Button("Copy") { model.copyOurKey() }.accessibilityLabel("Copy the line")
            }
            Text(
                "2. Compare this fingerprint with the one that your server or provider shows. Only then is it really your server:"
            )
            .fixedSize(horizontal: false, vertical: true)
            Text(keys.server.fingerprint).font(.callout.monospaced()).textSelection(.enabled)
            Toggle(
                "I have added the line, and the fingerprint is the same",
                isOn: $model.isServerConfirmed)
        } else {
            Button("Connect") { model.start { await $0.connect() } }
                .disabled(!model.server.isFilled)
        }
    }

    @ViewBuilder private var s3: some View {
        Text(
            model.opensExisting
                ? "These details are on your recovery sheet, except for the two access keys. You get those from your storage provider."
                : "Your storage provider tells you these details. If you can, use keys that only work for this one bucket."
        )
        .fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 10) {
            field("Address", "https://s3.example.com", $model.s3.endpoint)
            field("Region", "eu-central-1", $model.s3.region)
            field("Bucket", "", $model.s3.bucket)
            field("Folder (optional)", "", $model.s3.folder)
            field("Access key", "", $model.s3.keyID)
            GridRow {
                Text("Secret key").accessibilityHidden(true)
                SecureField("Secret key", text: $model.s3.secret, prompt: Text(""))
                    .labelsHidden().textFieldStyle(.roundedBorder)
            }
        }
    }

    private func field(_ name: String, _ example: String, _ text: Binding<String>) -> some View {
        GridRow {
            Text(name).accessibilityHidden(true)
            TextField(name, text: text, prompt: Text(example))
                .labelsHidden().textFieldStyle(.roundedBorder)
        }
    }
}

private struct FilesStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        Picker("What should be backed up?", selection: $model.scope) {
            ForEach(Selection.Scope.allCases, id: \.self) { choice($0).tag($0) }
        }
        .pickerStyle(.radioGroup).labelsHidden()
        Point(
            "icloud",
            "Files that are only in iCloud are included. Backfetch fetches them for the backup.")
        Point("folder.badge.minus", "You can leave out folders later, in Settings.")
        Point(
            "externaldrive.badge.xmark",
            "Other disks, other cloud services and photos that are only in iCloud are not included yet."
        )
    }

    private func choice(_ scope: Selection.Scope) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(scope == .myFiles ? "\(scope.title) (recommended)" : scope.title)
                .font(.smallHeading)
            Text(scope.explanation).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
        }
        .padding(.bottom, 8)
    }
}

private struct FoldersStep: View {
    var model: SetupModel

    var body: some View {
        if model.access == nil || !model.blocked.isEmpty {
            if model.scope == .everything { fullDiskAccess } else { explanation }
        }
        if model.isAskingForFolders {
            Text(
                "Please answer the questions of macOS. They appear one after the other. If you cancel, you can start again here."
            )
            .fixedSize(horizontal: false, vertical: true)
        } else if let access = model.access {
            answers(access)
        }
        if !model.isBusy {
            Button(buttonTitle) {
                model.start { await $0.askForFolders() }
            }
            .controlSize(.large)
        }
    }

    private var buttonTitle: LocalizedStringKey {
        if model.access != nil { return "Check Again" }
        return model.scope == .everything ? "Check Now" : "Ask Me Now"
    }

    @ViewBuilder private var explanation: some View {
        Text(
            "macOS protects your files and asks you about them, one place after the other. Click “Allow” each time."
        )
        .fixedSize(horizontal: false, vertical: true)
        Point("menubar.dock.rectangle", "Desktop, Documents and Downloads")
        Point("icloud", "iCloud Drive and the files that apps keep in iCloud")
        Point("photo.on.rectangle", "Music, films and photos")
        Point("externaldrive", "Your backup disk, if you use one")
        Text("Backfetch only opens the folders now. It does not read or download any files yet.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var fullDiskAccess: some View {
        Text("For “Everything”, Backfetch needs Full Disk Access:")
        VStack(alignment: .leading, spacing: 8) {
            Text("1. Open System Settings with the button below.")
            Text("2. Turn on Backfetch in the list. macOS asks for Touch ID or your password.")
            Text("3. Come back here and click “Check Now”.")
        }
        .fixedSize(horizontal: false, vertical: true)
        Button("Open System Settings", action: model.openFullDiskAccess).controlSize(.large)
        Text("macOS may want to reopen Backfetch. Setup then begins again, and nothing is lost.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func answers(_ access: [FolderAccess]) -> some View {
        if model.blocked.isEmpty {
            Label(
                "Backfetch can open all folders that will be backed up.",
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(Palette.plumText)
        } else {
            ProblemText(
                """
                Backfetch cannot open everything yet. Allow it in System Settings under “Privacy & \
                Security”, or leave the folder out. Otherwise no backup would be complete.
                """)
            ForEach(model.blocked, id: \.path) { folder in
                HStack {
                    VStack(alignment: .leading) {
                        Text(model.short(folder.path)).lineLimit(1).truncationMode(.middle)
                        Text(folder.answer == .refused ? "Not allowed" : "Not answered yet")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Leave Out") { model.leaveOut(folder) }
                        .accessibilityLabel("Leave out \(model.short(folder.path))")
                }
            }
        }
        ForEach(model.selection.leftOut, id: \.self) { path in
            Text("Left out: \(model.short(path))").foregroundStyle(.secondary)
        }
    }
}

private struct SheetStep: View {
    var model: SetupModel

    var body: some View {
        Text(
            "If this Mac is lost or broken, you need this sheet to get your files back. Without the key on it, nobody can open your backups. We do not have a copy."
        )
        .fixedSize(horizontal: false, vertical: true)
        if let sheet = model.sheet { SheetCard(sheet: sheet) }
        Text("Keep this somewhere other than on this Mac.").font(.smallHeading)
        Text(
            "Do not save it as a file on this Mac or in iCloud Drive. You can also put the key into a password manager that you can open without this Mac."
        )
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Print…") { model.start { await $0.printSheet() } }
                .buttonStyle(.borderedProminent)
            Button("Copy Key", action: model.copyKey)
        }
        .controlSize(.large)
        .disabled(model.sheet == nil)
    }
}

/// The lines of the recovery sheet that matter most.
struct SheetCard: View {
    var sheet: RecoverySheet

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recovery key").font(.smallHeading)
                Text(key).font(.title3.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Where the backup is").font(.smallHeading)
                Text(place).font(.callout.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var place: String {
        sheet.place.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
    }

    /// On two lines, broken between the groups.
    private var key: String {
        let groups = sheet.key.text.split(separator: "-")
        let half = groups.count / 2
        return groups.prefix(half).joined(separator: "-") + "-\n"
            + groups.dropFirst(half).joined(separator: "-")
    }
}

private struct CheckStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        Text(
            "The recovery key on your sheet has \(RecoveryKey.groupCount) groups of \(RecoveryKey.groupLength) characters. Type in these three. This makes sure that the sheet is there and can be read."
        )
        .fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 12) {
            ForEach(model.groups, id: \.self) { number in
                GridRow {
                    Text("Group \(number)").accessibilityHidden(true)
                    TextField(
                        "Group \(number)",
                        text: Binding(
                            get: { model.typed[number] ?? "" }, set: { model.typed[number] = $0 })
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospaced())
                    .autocorrectionDisabled()
                    .frame(width: 120)
                }
            }
        }
        .disabled(model.isBusy)
        Text(
            "Count the groups from the left. The first backup starts after this. To print the sheet again, go back."
        )
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct DoneStep: View {
    var body: some View {
        Text(
            "It can take many hours, above all if many files are only in iCloud. You can go on using your Mac. If it is interrupted, Backfetch tries again within an hour."
        )
        .fixedSize(horizontal: false, vertical: true)
        Point("clock", "After that, Backfetch backs up every hour by itself.")
        Point(
            "pawprint",
            "The dog in the menu bar shows how things are. It asks for you if something is wrong.")
    }
}

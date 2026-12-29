import BackfetchCore
import SwiftUI

/// The symbol of a backup destination, for its kind.
struct DestinationSymbol: View {
    var destination: Destination

    var body: some View {
        switch destination {
        case .folder: DiskSymbol()
        case .sftp: symbol("server.rack")
        case .s3: symbol("cloud.fill")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15)).foregroundStyle(Palette.accent)
            .frame(width: 22, height: 22).accessibilityHidden(true)
    }
}

/// A line of a list: the name of a destination, and what is wrong or when the last complete backup was.
struct DestinationLine: View {
    var destination: DestinationModel

    var body: some View {
        HStack(spacing: 12) {
            DestinationSymbol(destination: destination.saved.destination)
            VStack(alignment: .leading, spacing: 0) {
                Text(destination.name).textStyle(.body).lineLimit(1).truncationMode(.middle)
                if let problem = destination.problemTitle {
                    HStack(spacing: 6) {
                        WarningSign(size: 12)
                        Text(problem).textStyle(.small).lineLimit(1)
                    }
                    .foregroundStyle(Palette.warning)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Problem: \(problem)")
                } else {
                    Text(destination.stateTitle).textStyle(.small).lineLimit(1)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(destination.name)
    }
}

/// The few details that each destination has for itself, below the list in the settings.
struct DestinationDetails: View {
    @Bindable var model: DestinationSettings

    private var destination: DestinationModel { model.destination }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(destination.name).textStyle(.smallTitle).accessibilityAddTraits(.isHeader)
            LinedGroup {
                if destination.needsAttention {
                    ProblemText(destination.text).padding(.horizontal, 16).padding(.vertical, 12)
                }
                if let problem = destination.problem {
                    ProblemText(problem).padding(.horizontal, 16).padding(.vertical, 12)
                }
                GroupLine("Backups go to", value: destination.saved.destination.words)
                if model.needsSizeLimit { sizeLimit }
                login
                GroupLine("Recovery sheet") {
                    Button("Show or Print…") { Task { await model.showSheet() } }
                        .buttonStyle(.small)
                }
            }
        }
        .disabled(model.isBusy)
        .sheet(
            isPresented: Binding(get: { model.sheet != nil }, set: { if !$0 { model.hideSheet() } })
        ) {
            if let sheet = model.sheet { RecoverySheetView(model: model, sheet: sheet) }
        }
        .sheet(
            isPresented: Binding(
                get: { model.newSizeLimit != nil }, set: { if !$0 { model.closeSizeLimit() } })
        ) {
            SizeLimitView(model: model)
        }
        .sheet(
            isPresented: Binding(
                get: { model.isEnteringLogin }, set: { if !$0 { model.forgetLogin() } })
        ) {
            LoginView(model: model)
        }
    }

    @ViewBuilder private var sizeLimit: some View {
        GroupLine(
            "Size limit",
            detail: model.sizeLimit == nil
                ? nil
                : "When it is reached, the oldest backups are removed, but one for each of the last 30 days always stays."
        ) {
            HStack(spacing: 12) {
                if let limit = model.sizeLimit {
                    Text("\(limit / 1_000_000_000) GB").textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                }
                Button(model.sizeLimit == nil ? "Set…" : "Change…", action: model.editSizeLimit)
                    .buttonStyle(.small)
                    .accessibilityLabel("Change how much space the backups may use")
            }
        }
        if model.sizeLimit == nil {
            ProblemText("No limit is set, so the backups can fill up all of the storage.")
                .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    @ViewBuilder private var login: some View {
        switch destination.saved.destination {
        case .folder: EmptyView()
        case .sftp(let server):
            GroupLine("Login", value: "“\(server.user)”, with the SSH key of Backfetch")
        case .s3:
            GroupLine(
                "Login",
                detail:
                    "Only needed if the access keys were changed, or if Backfetch cannot read them."
            ) {
                Button("Enter Again…") { model.isEnteringLogin = true }.buttonStyle(.small)
                    .accessibilityLabel("Enter the access keys of the storage again")
            }
        }
    }

}

extension Destination {
    /// Where the backups are, below the name of the destination. That can have a number that is not a part of the name
    /// of the disk, so it is not said here again.
    var words: String {
        switch self {
        case .folder(let folder):
            folder.path.isEmpty ? "The whole disk" : "The folder “\(folder.path)” on this disk"
        case .sftp(let server): "\(server.host), folder “\(server.path)”"
        case .s3(let storage): "\(storage.endpoint), bucket “\(storage.bucket)”"
        }
    }
}

/// Says what removing a destination means before anything is changed.
struct RemoveDestinationView: View {
    var app: AppModel
    var destination: DestinationModel
    var close: () -> Void

    private var isLast: Bool { !app.destinations.contains { $0 !== destination } }
    private var isBusy: Bool { destination.switching != nil }
    /// Where the button is that opens the backups after this. With one location left, the restore window begins there.
    private var wayToRestore: String {
        switch app.destinations.count {
        case ...1: "“Add Backup Location…” in the menu, then"
        case 2: "“Restore…” in the menu, then “Choose Another…”, then"
        default: "“Restore…” in the menu, then"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Remove “\(destination.name)”?").textStyle(.title)
                .accessibilityAddTraits(.isHeader)
            if isLast {
                ProblemText(
                    "This is the only backup location. After this, nothing is backed up until you add another one."
                )
            }
            Notes(
                [
                    "No more backups go there. If one is running, it is stopped.",
                    "The backups that are stored there stay, and so does the recovery key on this Mac. Keep the recovery sheet: with it, you can still restore files from there.",
                    "To do that, click \(wayToRestore) “Restore from an Existing Backup…”.",
                    "If you add it again later, it begins with new backups in a new folder.",
                ]
                    + (app.browse.isShowing(destination.id)
                        ? ["Its backups are ejected from Finder."] : [])
                    + (isLast || app.isTurnedOff
                        ? [] : ["The backups to all other locations go on."]),
                color: Palette.text)
            HStack(spacing: 10) {
                if isBusy {
                    Spinner().accessibilityHidden(true)
                    Text("This can take a minute.").textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                }
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Remove") {
                    Task {
                        await app.remove(destination)
                        close()
                    }
                }
                .isDefaultButton()
            }
            .disabled(isBusy)
        }
        .dialog(width: 540)
    }
}

/// The recovery sheet, after setup.
struct RecoverySheetView: View {
    var model: DestinationSettings
    var sheet: RecoverySheet

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recovery sheet").textStyle(.title).accessibilityAddTraits(.isHeader)
                NameNote("For", model.destination.name)
            }
            SheetCard(sheet: sheet)
            Text(
                "Keep this somewhere other than on this Mac. The printed sheet also says how to get your files back without Backfetch."
            )
            .textStyle(.body)
            HStack {
                Button("Print…", action: model.printSheet).buttonStyle(.secondary)
                Button("Copy Key", action: model.copyKey).buttonStyle(.secondary)
                Spacer()
                Button("Done", action: model.hideSheet).isDefaultButton()
            }
        }
        .dialog(width: 540)
    }
}

/// Typing in the recovery key again, which is the same for all destinations.
struct KeyView: View {
    @Bindable var model: SettingsModel
    var app: AppModel

    private var hasS3: Bool {
        app.destinations.contains {
            if case .s3 = $0.saved.destination { true } else { false }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Enter the recovery key again").textStyle(.title)
                .accessibilityAddTraits(.isHeader)
            Text(
                "macOS sometimes no longer lets Backfetch read the key, for example after an update. Your backups are still there. The key is on your recovery sheet."
            )
            .textStyle(.body)
            InputField(
                "Recovery key", text: $model.typedKey, placeholder: "Recovery key",
                style: .code(14, lineHeight: 20))
            if hasS3 {
                Text(
                    "If the login of your cloud storage cannot be read either, enter both there: click the location in the settings, then “Enter Again…”."
                )
                .textStyle(.small).foregroundStyle(Palette.secondaryText)
            }
            if let problem = model.problem { ProblemText(problem) }
            HStack(spacing: 10) {
                Spacer()
                if model.isBusy {
                    Spinner().accessibilityLabel("Trying the key")
                }
                Button("Cancel", action: model.forgetKey)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await model.saveKey(for: app) } }
                    .isDefaultButton().disabled(!model.canSaveKey)
            }
        }
        .dialog(width: 540)
    }
}

/// Typing in the access keys of cloud storage again.
struct LoginView: View {
    @Bindable var model: DestinationSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enter the login again").textStyle(.title).accessibilityAddTraits(.isHeader)
                NameNote("For", model.destination.name)
            }
            Text("You get both access keys from your storage provider.").textStyle(.body)
            VStack(spacing: 10) {
                InputField(
                    "Access key", text: $model.s3KeyID, placeholder: "Access key of the storage")
                InputField(
                    "Secret key", text: $model.s3Secret, placeholder: "Secret key of the storage",
                    isSecret: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Only if Backfetch says that it cannot read the recovery key either:")
                    .textStyle(.small).foregroundStyle(Palette.secondaryText)
                InputField(
                    "Recovery key", text: $model.typedKey,
                    placeholder: "Recovery key, from your recovery sheet",
                    style: .code(14, lineHeight: 20))
            }
            if let problem = model.problem { ProblemText(problem) }
            HStack(spacing: 10) {
                Spacer()
                if model.isBusy {
                    Spinner().accessibilityLabel("Trying the login")
                }
                Button("Cancel", action: model.forgetLogin)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await model.saveLogin() } }
                    .isDefaultButton().disabled(!model.canSaveLogin)
            }
        }
        .dialog(width: 540)
    }
}

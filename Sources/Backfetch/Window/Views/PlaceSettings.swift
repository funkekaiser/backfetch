import BackfetchCore
import SwiftUI

/// The lines of the settings that each place for the backups has.
struct PlaceLines: View {
    @Bindable var model: SettingsModel
    /// Of the same place.
    var app: AppModel
    var changePlace: () -> Void

    var body: some View {
        GroupLine("Backups go to", value: destination) {
            Button("Change…", action: changePlace).buttonStyle(.small)
                .accessibilityLabel("Change where the backups go")
        }
        if model.needsSizeLimit { sizeLimit }
        GroupLine("Recovery sheet") {
            Button("Show or Print…") { Task { await model.showSheet() } }
                .buttonStyle(.small)
        }
        .sheet(
            isPresented: Binding(get: { model.sheet != nil }, set: { if !$0 { model.hideSheet() } })
        ) {
            if let sheet = model.sheet { RecoverySheetView(model: model, sheet: sheet) }
        }
        GroupLine(
            "Recovery key",
            detail: "Only needed if Backfetch says that it cannot read the key."
        ) {
            Button("Enter Again…") { model.isEnteringKeys = true }.buttonStyle(.small)
        }
        .sheet(
            isPresented: Binding(
                get: { model.isEnteringKeys }, set: { if !$0 { model.forgetKeys() } })
        ) {
            KeysView(model: model, app: app)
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
        .sheet(
            isPresented: Binding(
                get: { model.newSizeLimit != nil }, set: { if !$0 { model.closeSizeLimit() } })
        ) {
            SizeLimitView(model: model, name: app.name)
        }
        if model.sizeLimit == nil {
            ProblemText("No limit is set, so the backups can fill up all of the storage.")
                .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private var disk: String? { model.settings?.placeName.map { "“\($0)”" } }

    private var destination: String {
        switch model.settings?.destination {
        case nil: "–"
        case .folder(let folder):
            folder.path.isEmpty
                ? disk ?? "A disk" : "The folder “\(folder.path)” on \(disk ?? "a disk")"
        case .sftp(let server): "\(server.host), folder “\(server.path)”"
        case .s3(let storage): "\(storage.endpoint), bucket “\(storage.bucket)”"
        }
    }
}

/// The end of the lines of the second place.
struct RemovePlaceLine: View {
    var app: AppModel
    @State private var isAsking = false

    var body: some View {
        GroupLine("Stop using this place", detail: "The backups that are stored there stay.") {
            Button("Stop Using…") { isAsking = true }
                .buttonStyle(.small)
                .disabled(!app.canRemove)
        }
        .sheet(isPresented: $isAsking) { RemovePlaceView(app: app) { isAsking = false } }
        if let problem = app.problem ?? app.jobProblem {
            ProblemText(problem).padding(.horizontal, 16).padding(.vertical, 12)
        }
    }
}

/// Says what that means before anything is changed.
struct RemovePlaceView: View {
    var app: AppModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Stop using “\(app.name ?? "")”?").textStyle(.title)
                .accessibilityAddTraits(.isHeader)
            Notes(
                [
                    "No more backups go there. If one is running, it is stopped.",
                    "The backups that are stored there stay. Keep their recovery sheet: with it, you can still restore files from them.",
                ] + (app.isTurnedOff ? [] : ["The backups to your first place go on."]),
                color: Palette.text)
            HStack(spacing: 10) {
                if app.switching != nil {
                    Spinner().accessibilityHidden(true)
                    Text("This can take a minute.").textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                }
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Stop Using") {
                    Task {
                        await app.remove()
                        close()
                    }
                }
                .isDefaultButton()
            }
            .disabled(app.switching != nil)
        }
        .dialog(width: 540)
    }
}

/// The recovery sheet, after setup.
struct RecoverySheetView: View {
    var model: SettingsModel
    var sheet: RecoverySheet

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Recovery sheet").textStyle(.title).accessibilityAddTraits(.isHeader)
            SheetCard(sheet: sheet)
            Text(
                "Keep this somewhere other than on this Mac. The printed sheet also says how to get your files back without Backfetch."
            )
            .textStyle(.body)
            HStack {
                Button("Print…", action: model.printSheet).buttonStyle(.secondary)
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
    var app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enter the recovery key again").textStyle(.title)
                    .accessibilityAddTraits(.isHeader)
                PlaceNote("For", app.name)
            }
            Text(
                "macOS sometimes no longer lets Backfetch read the key, for example after an update. Your backups are still there. The key is on your recovery sheet."
            )
            .textStyle(.body)
            VStack(spacing: 10) {
                InputField(
                    "Recovery key", text: $model.typedKey, placeholder: "Recovery key",
                    style: .code(14, lineHeight: 20))
                if model.needsS3Keys {
                    InputField(
                        "Access key", text: $model.s3KeyID, placeholder: "Access key of the storage"
                    )
                    InputField(
                        "Secret key", text: $model.s3Secret,
                        placeholder: "Secret key of the storage", isSecret: true)
                }
            }
            if let problem = model.problem { ProblemText(problem) }
            HStack(spacing: 10) {
                Spacer()
                if model.isBusy {
                    Spinner().accessibilityLabel("Trying the key")
                }
                Button("Cancel", action: model.forgetKeys)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await model.saveKeys(for: app) } }
                    .isDefaultButton().disabled(!model.canSaveKeys)
            }
        }
        .dialog(width: 540)
    }
}

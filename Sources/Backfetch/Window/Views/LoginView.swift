import BackfetchCore
import SwiftUI

/// Changing how Backfetch gets to backups that are there already.
struct LoginView: View {
    @Bindable var model: LoginModel
    var showSheet: () -> Void

    private static let labelWidth = 90.0

    var body: some View {
        if model.isSheetOutdated {
            outdatedSheet
        } else {
            Dialog("Edit login", for: model.destination.name) {
                Group {
                    switch model.destination.saved.destination {
                    case .folder: EmptyView()
                    case .sftp(let server): fields(for: server)
                    case .s3(let storage): fields(for: storage)
                    }
                    recoveryKey
                }
                .disabled(model.isBusy)
                Text(model.whatHappens)
                    .textStyle(.small).foregroundStyle(Palette.secondaryText)
                if let problem = model.problem {
                    ProblemText(problem)
                    if model.isNewLoginUnsaved {
                        Text("The new login was not saved.").textStyle(.body)
                    }
                }
                buttons
            }
            .task { await model.loadOurKey() }
        }
    }

    @ViewBuilder private func fields(for server: Destination.SFTP) -> some View {
        Text(
            "Your backups stay where they are: in the folder “\(server.path)” on the server. Change here how Backfetch gets there."
        )
        .textStyle(.body)
        VStack(spacing: 8) {
            NamedField(name: "Server", text: $model.server.host, labelWidth: Self.labelWidth)
            NamedField(name: "Port", text: $model.server.port, labelWidth: Self.labelWidth)
            NamedField(name: "User name", text: $model.server.user, labelWidth: Self.labelWidth)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "The server only lets Backfetch in if this line is in the file “authorized_keys” there:"
            )
            .textStyle(.body)
            HStack(spacing: 12) {
                // The button takes all of it.
                Text(model.ourKey ?? "").textStyle(.code(12, lineHeight: 17))
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy SSH Key", action: model.copyOurKey).buttonStyle(.small)
                    .disabled(model.ourKey == nil)
            }
        }
        if let key = model.newServerKey {
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "This server shows another key than the one before. That is normal if it is a new server, or was set up anew. Otherwise somebody else may be in its place. Compare this fingerprint with the one that your server or provider shows:"
                )
                .textStyle(.body)
                Text(key.fingerprint).textStyle(.code(12, lineHeight: 17)).textSelection(.enabled)
                Toggle(isOn: $model.isServerConfirmed) {
                    Text("The fingerprint is the same").textStyle(.body)
                }
                .toggleStyle(.tickBox)
            }
        }
    }

    @ViewBuilder private func fields(for storage: Destination.S3) -> some View {
        Text(
            "You get both access keys from your storage provider. They have to work for the bucket “\(storage.bucket)”, where your backups are."
        )
        .textStyle(.body)
        VStack(spacing: 8) {
            NamedField(name: "Access key", text: $model.s3KeyID, labelWidth: Self.labelWidth)
            NamedField(
                name: "Secret key", text: $model.s3Secret, labelWidth: Self.labelWidth,
                isSecret: true)
        }
    }

    private var recoveryKey: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Only if Backfetch says that it cannot read the recovery key either:")
                .textStyle(.small).foregroundStyle(Palette.secondaryText)
            InputField(
                "Recovery key", text: $model.typedKey,
                placeholder: "Recovery key, from your recovery sheet",
                style: .code(14, lineHeight: 20))
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if model.isBusy {
                Spinner().accessibilityHidden(true)
                Text("Trying the new login").textStyle(.small)
                    .foregroundStyle(Palette.secondaryText)
            }
            Spacer()
            Button("Cancel", action: model.close).isCancelButton()
            Button("Save", action: model.start).isDefaultButton().disabled(!model.canSave)
        }
    }

    private var outdatedSheet: some View {
        Dialog("Print a new recovery sheet", for: model.destination.name) {
            Text(
                "The new login works and is saved. Your printed recovery sheet still has the old one. Print a new sheet, so that you can also get to your backups without this Mac. The recovery key is the same as before."
            )
            .textStyle(.body)
            HStack(spacing: 10) {
                Spacer()
                Button("Later", action: model.close).isCancelButton()
                Button("Show or Print…") {
                    model.close()
                    showSheet()
                }
                .isDefaultButton()
            }
        }
    }
}

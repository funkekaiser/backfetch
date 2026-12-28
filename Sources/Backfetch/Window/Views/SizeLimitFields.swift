import SwiftUI

/// Typing in how much space the backups may use, in setup and in the settings.
struct SizeLimitFields: View {
    @Binding var form: SizeLimitForm
    var isMeasuring: Bool
    /// Adds up the size of the files.
    var measure: () -> Void
    /// When a change counts, or where it can be made later.
    var lastNote: LocalizedStringKey?

    var body: some View {
        HStack(spacing: 12) {
            InputField("Size limit in GB", text: $form.gigabytes, alignment: .trailing)
                .frame(width: 120)
            Text("GB").textStyle(.body).accessibilityHidden(true)
            if !isMeasuring, form.filesSize == nil {
                Button("Suggest a Limit", action: measure).buttonStyle(.small)
            }
        }
        if isMeasuring {
            Text("Backfetch is adding up the size of your files. This can take a few minutes.")
                .textStyle(.body).foregroundStyle(Palette.secondaryText)
        } else if let size = form.filesSize {
            Text(
                "Your files take up \(size.formatted(.byteCount(style: .file))), including those that are only in iCloud. Twice as much is a good limit."
            )
            .textStyle(.body).foregroundStyle(Palette.secondaryText)
        }
        if form.isWrong {
            ProblemText("Enter a whole number of gigabytes, such as 500.")
        } else if form.isTooLow {
            ProblemText(
                "This is less than your files take up. The backups will probably need more, and Backfetch cannot keep to this limit then."
            )
        }
        Notes(
            texts: [
                "When the limit is reached, Backfetch removes the oldest backups.",
                "Choose no more than your server or your storage plan has room for.",
            ] + (lastNote.map { [$0] } ?? []))
    }
}

/// Changing the limit in the settings.
struct SizeLimitView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("How much space may the backups use?").textStyle(.title)
                .accessibilityAddTraits(.isHeader)
            SizeLimitFields(
                form: Binding(
                    get: { model.newSizeLimit ?? SizeLimitForm() },
                    // Not after the page was closed, or it would open again.
                    set: { if model.newSizeLimit != nil { model.newSizeLimit = $0 } }),
                isMeasuring: model.isMeasuring, measure: model.measureFiles,
                lastNote: "A change counts from the next backup on.")
            if let problem = model.problem { ProblemText(problem) }
            HStack(spacing: 10) {
                Spacer()
                if model.isMeasuring {
                    ProgressView().controlSize(.small).accessibilityLabel("Please wait")
                }
                Button("Cancel", action: model.closeSizeLimit)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await model.saveSizeLimit() } }
                    .isDefaultButton().disabled(!model.canSaveSizeLimit)
            }
        }
        .dialog(width: 540)
    }
}

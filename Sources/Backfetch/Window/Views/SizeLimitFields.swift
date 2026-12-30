import BackfetchCore
import SwiftUI

/// Typing in how much space the backups may use, in setup and in the settings.
struct SizeLimitFields: View {
    @Binding var form: SizeLimitForm
    var isMeasuring: Bool
    /// The last remark, about later changes.
    var note: LocalizedStringKey
    /// Adds up the size of the files.
    var measure: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            InputField("Size limit in GB", text: $form.gigabytes, alignment: .trailing)
                .frame(width: 120)
            Text("GB").textStyle(.body).accessibilityHidden(true)
        }
        if isMeasuring {
            Text("Backfetch is adding up the size of your files. This can take a few minutes.")
                .textStyle(.body).foregroundStyle(Palette.secondaryText)
        } else if let size = form.filesSize {
            Text(
                "Your files take up at least \(size.bytesInEnglish()), including those that are only in iCloud. Twice as much is a good limit."
            )
            .textStyle(.body).foregroundStyle(Palette.secondaryText)
        } else {
            Button("Suggest a Limit", action: measure).buttonStyle(.secondary)
        }
        if form.isWrong {
            ProblemText("Enter a whole number of gigabytes, such as 500.")
        } else if form.isTooLow {
            ProblemText(
                "This is less than your files take up. The backups will probably need more, and Backfetch cannot keep to this limit then."
            )
        }
        Notes(
            "When the limit is reached, Backfetch removes the oldest backups, but always keeps one for each of the last 30 days.",
            "Choose no more than your server or your storage plan has room for.", note)
    }
}

/// Changing the limit in the settings.
struct SizeLimitView: View {
    @Bindable var model: DestinationSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("How much space may the backups use?").textStyle(.title)
                    .accessibilityAddTraits(.isHeader)
                NameNote("For", model.destination.name)
            }
            SizeLimitFields(
                form: Binding(
                    get: { model.newSizeLimit ?? SizeLimitForm() },
                    // Not after the page was closed, or it would open again.
                    set: { if model.newSizeLimit != nil { model.newSizeLimit = $0 } }),
                isMeasuring: model.isMeasuring, note: "A change counts from the next backup on.",
                measure: model.measureFiles)
            if let problem = model.problem { ProblemText(problem) }
            HStack(spacing: 10) {
                Spacer()
                if model.isMeasuring {
                    Spinner().accessibilityLabel("Please wait")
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

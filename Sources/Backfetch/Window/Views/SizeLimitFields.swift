import SwiftUI

/// Typing in how much space the backups may use, in setup and in the settings.
struct SizeLimitFields: View {
    @Binding var form: SizeLimitForm
    var isMeasuring: Bool
    /// Adds up the size of the files.
    var measure: () -> Void

    var body: some View {
        HStack {
            TextField("Size limit in GB", text: $form.gigabytes, prompt: Text(""))
                .labelsHidden().textFieldStyle(.roundedBorder).font(.title3)
                .multilineTextAlignment(.trailing)
                .frame(width: 120)
            Text("GB").font(.title3).accessibilityHidden(true)
        }
        if isMeasuring {
            Text("Backfetch is adding up the size of your files. This can take a few minutes.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let size = form.filesSize {
            Text(
                "Your files take up at least \(size.formatted(.byteCount(style: .file))), including those that are only in iCloud. Twice as much is a good limit."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Button("Suggest a Limit", action: measure)
        }
        if form.isWrong {
            ProblemText("Enter a whole number of gigabytes, such as 500.")
        } else if form.isTooLow {
            ProblemText(
                "This is less than your files take up. The backups will probably need more, and Backfetch cannot keep to this limit then."
            )
        }
        Point(
            "clock.arrow.circlepath",
            "When the limit is reached, Backfetch removes the oldest backups, but none from the last 30 days."
        )
        Point(
            "externaldrive.badge.icloud",
            "Choose no more than your server or your storage plan has room for.")
    }
}

/// Changing the limit in the settings.
struct SizeLimitView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How much space may the backups use?").font(.heading)
                .accessibilityAddTraits(.isHeader)
            SizeLimitFields(
                form: Binding(
                    get: { model.newSizeLimit ?? SizeLimitForm() },
                    // Not after the page was closed, or it would open again.
                    set: { if model.newSizeLimit != nil { model.newSizeLimit = $0 } }),
                isMeasuring: model.isMeasuring, measure: model.measureFiles)
            Point("clock", "A change counts from the next backup on.")
            if let problem = model.problem { ProblemText(problem) }
            HStack {
                Spacer()
                if model.isMeasuring {
                    ProgressView().controlSize(.small).accessibilityLabel("Please wait")
                }
                Button("Cancel", action: model.closeSizeLimit).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await model.saveSizeLimit() } }
                    .isDefaultButton().disabled(!model.canSaveSizeLimit)
            }
        }
        .padding(20)
        .frame(width: 500)
        .tint(Palette.plum)
    }
}

import BackfetchCore
import SwiftUI

/// What the last backup missed, with the reason for each, and all that is known about damage.
struct DetailsView: View {
    var model: AppModel
    var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.isDamaged ? "Your backups are damaged" : "What the last backup missed")
                .font(.heading).accessibilityAddTraits(.isHeader)
            content
            if let problem = settings.problem { ProblemText(problem) }
        }
        .padding(20)
        .frame(
            minWidth: 520, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity,
            alignment: .topLeading
        )
        .tint(Palette.plum)
        // SwiftUI can run this again while the window is open, and that would remove a problem from it.
        .task { if settings.settings == nil { await settings.load() } }
    }

    @ViewBuilder private var content: some View {
        switch model.state.status?.lastAttempt?.outcome {
        case .incomplete(let missed) where missed.isEmpty:
            if !model.isDamaged { Text("Something may be missing, but it is not known what.") }
            Text(model.details).fixedSize(horizontal: false, vertical: true)
        case .incomplete(let missed):
            Text(model.missedFilesText).fixedSize(horizontal: false, vertical: true)
            List(missed, id: \.path) { item in row(item) }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
        case .complete where !model.isDamaged:
            Text("Nothing. The last backup was complete.")
        case .complete, .failed, .waitingForDisk, nil:
            Text(model.details).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ item: MissedItem) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.mac.short(item.path)).fontWeight(.medium).lineLimit(2)
                    .truncationMode(.middle)
                Text(settings.mac.short(item.explanation)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if item.hasDoubtfulCopy {
                    Text("There is a copy in the backup, but it may not be usable.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            Spacer()
            if settings.leftOut.contains(item.path) {
                Text("Left out from now on").foregroundStyle(.secondary)
            } else {
                Button("Leave Out") { Task { await settings.leaveOut(paths: [item.path]) } }
                    .disabled(settings.isBusy)
                    .accessibilityLabel("Leave out \(settings.mac.short(item.path))")
            }
        }
        .padding(.vertical, 4)
    }
}

import BackfetchCore
import SwiftUI

/// What the last backup missed, with the reason for each, and all that is known about damage.
struct DetailsView: View {
    var model: AppModel
    var settings: SettingsModel
    var title = AppWindow.details.title

    var body: some View {
        WindowFrame(title: title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(
                        model.isDamaged ? "Your backups are damaged" : "What the last backup missed"
                    )
                    .textStyle(.title).accessibilityAddTraits(.isHeader)
                    // Above a list that can be long.
                    if let problem = settings.problem { ProblemText(problem) }
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 8, leading: 28, bottom: 28, trailing: 28))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(
            minWidth: 480, idealWidth: 580, maxWidth: .infinity, minHeight: 300, idealHeight: 511,
            maxHeight: .infinity
        )
        // SwiftUI can run this again while the window is open, and that would remove a problem from it.
        .task { if settings.settings == nil { await settings.load() } }
    }

    @ViewBuilder private var content: some View {
        switch model.state.status?.lastAttempt?.outcome {
        case .incomplete(let missed) where missed.isEmpty:
            if !model.isDamaged {
                Text("Something may be missing, but it is not known what.").textStyle(.body)
            }
            details
        case .incomplete(let missed):
            Text(model.missedFilesText).textStyle(.body).textSelection(.enabled)
            guide
            // Only draws what is visible, because thousands of files can be missing.
            LazyVStack(spacing: 0) {
                ForEach(missed, id: \.self) { item in
                    if item != missed.first { Line().padding(.horizontal, 16) }
                    row(item)
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        case .complete where !model.isDamaged:
            Text("Nothing. The last backup was complete.").textStyle(.body)
        case .complete, .failed, .waitingForDisk, nil: details
        }
    }

    @ViewBuilder private var details: some View {
        Text(model.details).textStyle(.body).textSelection(.enabled)
        guide
    }

    @ViewBuilder private var guide: some View {
        if model.isDamaged, let guide = URL(string: Status.repairGuide) {
            Link("How to repair damaged backups…", destination: guide).buttonStyle(.textLink)
        }
    }

    private func row(_ item: MissedItem) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(settings.mac.short(item.path)).textStyle(.strong)
                Text(settings.mac.short(item.explanation)).textStyle(.small)
                    .foregroundStyle(Palette.secondaryText)
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            if settings.leftOut.contains(item.path) {
                Text("Left out from now on").textStyle(.small).lineLimit(1)
                    .foregroundStyle(Palette.secondaryText).layoutPriority(1)
            } else {
                Button("Leave Out") { Task { await settings.leaveOut(paths: [item.path]) } }
                    .buttonStyle(.small).fixedSize()
                    .disabled(settings.isBusy)
                    .accessibilityLabel("Leave out \(settings.mac.short(item.path))")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }
}

import BackfetchCore
import SwiftUI

/// What the last backup missed, with the reason for each, and all else that the menu has no room for.
struct DetailsView: View {
    var model: DestinationModel
    var settings: SettingsModel
    var title = "Details"

    var body: some View {
        WindowFrame(title: title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(heading).textStyle(.title).accessibilityAddTraits(.isHeader)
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
    }

    private var heading: String {
        if model.isDamaged { return "Your backups are damaged" }
        if model.hasMissedFiles || !model.hasMore { return "What the last backup missed" }
        return model.problemTitle ?? "How your backups are"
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
            technicalDetails
            let leftOut = Set(settings.leftOut)
            // Only makes the rows that are visible, because thousands of files can be missing. That needs exactly
            // one view for each file. With a second one for some, SwiftUI makes all rows to count them.
            LazyVStack(spacing: 0) {
                ForEach(missed.indices, id: \.self) { index in
                    MissedRow(
                        item: missed[index], isFirst: index == 0,
                        isLeftOut: leftOut.contains(missed[index].path), settings: settings)
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        case .complete where !model.isDamaged && !model.hasMore:
            Text("Nothing. The last backup was complete.").textStyle(.body)
        case .complete, .failed, .stopped, .waitingForDisk, .waitingForWiFi, nil:
            details
        }
    }

    @ViewBuilder private var details: some View {
        Text(model.details).textStyle(.body).textSelection(.enabled)
        guide
        technicalDetails
    }

    @ViewBuilder private var technicalDetails: some View {
        if let details = model.technicalDetails {
            Text("Details: \(details)").textStyle(.small).textSelection(.enabled)
                .foregroundStyle(Palette.secondaryText)
        }
    }

    @ViewBuilder private var guide: some View {
        if model.isDamaged, let guide = URL(string: Status.repairGuide) {
            Link("How to repair damaged backups…", destination: guide).buttonStyle(.textLink)
        }
    }
}

private struct MissedRow: View {
    var item: MissedItem
    var isFirst: Bool
    var isLeftOut: Bool
    var settings: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            if !isFirst { Line().padding(.horizontal, 16) }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(settings.mac.short(item.path)).textStyle(.strong)
                    Text(settings.mac.short(item.explanation)).textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                    if let details = item.details {
                        Text("Details: \(settings.mac.short(details))").textStyle(.small)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                if isLeftOut {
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
}

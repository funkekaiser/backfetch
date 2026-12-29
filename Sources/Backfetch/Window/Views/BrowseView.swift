import BackfetchCore
import SwiftUI

/// The window for "Browse Backups in Finder": the question from which destination, or how opening them goes. It closes
/// itself as soon as they are in Finder.
struct BrowseWindow: View {
    var app: AppModel
    var model: BrowseModel
    var openSettings: () -> Void = {}
    var close: () -> Void = {}
    /// Only set from outside for pictures.
    @State var showsDetails = false

    var body: some View {
        Group {
            switch model.work {
            case .choosing: question
            // Until the window is closed.
            case .connecting, .done: connecting
            case .failed(let problem): failed(problem)
            case .noBackups: noBackups
            case .someAreDamaged: someAreDamaged
            }
        }
        .frame(
            minWidth: 760, idealWidth: 820, maxWidth: .infinity, minHeight: 480, idealHeight: 580,
            maxHeight: .infinity
        )
        .onChange(of: model.work, initial: true) {
            if model.work == .done { close() }
        }
    }

    private var question: some View {
        PanelWindow(
            title: AppWindow.browse.title, heading: "Which backups do you want to browse?",
            content: {
                Text("Each location has backups of its own.").textStyle(.body)
                SourceCards(destinations: app.destinations, choose: model.choose)
            },
            footer: { EmptyView() }
        )
        // If only one is left, there is nothing to choose any more.
        .onChange(of: app.destinations.map(\.id)) {
            if model.work == .choosing { model.open(app.destinations) }
        }
    }

    private func page(
        _ heading: LocalizedStringKey, dogHasFile: Bool, @ViewBuilder content: () -> some View
    ) -> some View {
        PanelWindow(
            title: AppWindow.browse.title, heading: heading, dogHasFile: dogHasFile, top: 80,
            content: {
                NameNote("From", app.hasSeveral ? model.destination?.name : nil)
                content()
            }, footer: { EmptyView() })
    }

    private var connecting: some View {
        page("Opening your backups", dogHasFile: true) {
            HStack(spacing: 10) {
                Spinner().accessibilityHidden(true)
                Text("They appear in Finder in a moment.").textStyle(.body)
            }
            Text("A sleeping disk or a slow server can take longer.").textStyle(.small)
                .foregroundStyle(Palette.secondaryText)
            Button("Cancel") { app.hasSeveral ? model.close() : close() }
                .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
        }
    }

    private func failed(_ problem: BrowseProblem) -> some View {
        page("Your backups could not be opened", dogHasFile: false) {
            ProblemText(problem.description)
            if problem.needsRepair {
                repairGuide
            } else {
                Text("Nothing in your backups was changed.").textStyle(.body)
            }
            HStack(spacing: 10) {
                if problem.needsKeys {
                    Button("Open Settings…", action: openSettings).isDefaultButton()
                }
                if problem.needsKeys || problem.needsRepair {
                    tryAgain.buttonStyle(.secondary)
                } else {
                    tryAgain.isDefaultButton()
                }
                chooseAnother
            }
            if let details = problem.details {
                Button(showsDetails ? "Hide Details" : "Show Details") { showsDetails.toggle() }
                    .buttonStyle(.textLink)
                if showsDetails {
                    Text(app.mac.short(details)).textStyle(.small).textSelection(.enabled)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
    }

    private var tryAgain: some View {
        Button("Try Again") {
            if let destination = model.destination { model.choose(destination) }
        }
    }

    @ViewBuilder private var chooseAnother: some View {
        if app.hasSeveral {
            Button("Choose Another…", action: model.close).buttonStyle(.secondary)
                .accessibilityLabel("Choose another backup location")
        }
    }

    @ViewBuilder private var repairGuide: some View {
        if let guide = URL(string: Status.repairGuide) {
            Link("How to repair damaged backups…", destination: guide).buttonStyle(.textLink)
        }
    }

    private var noBackups: some View {
        page("No backups yet", dogHasFile: false) {
            Text(NoBackupsYet().description).textStyle(.body)
            HStack(spacing: 10) {
                Button("Done", action: close).isDefaultButton()
                chooseAnother
            }
        }
    }

    private var someAreDamaged: some View {
        page("Some backups are damaged", dogHasFile: false) {
            ProblemText(
                "Some backups in this location are damaged. They may be missing in Finder, or some of their files may not open. You can use everything else there."
            )
            repairGuide
            Button("Done", action: close).isDefaultButton()
        }
    }
}

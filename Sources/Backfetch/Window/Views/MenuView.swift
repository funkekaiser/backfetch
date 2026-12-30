import BackfetchCore
import SwiftUI

/// The windows that can be opened from the menu.
enum AppWindow: Hashable {
    case setup
    /// What the last backup to this destination missed.
    case details(UUID)
    case browse
    case restore
    case settings
}

/// What appears below the dog in the menu bar.
struct MenuView: View {
    var app: AppModel
    var open: (AppWindow) -> Void
    /// Shows the only recovery sheet.
    var showSheet: () -> Void
    var quit: () -> Void
    var newVersion: NewVersion?
    /// So that all of it is on the screen.
    var maxHeight = Double.infinity

    var body: some View {
        Group {
            if app.isAskingToQuit {
                question
            } else {
                AboveFixed(maxHeight: maxHeight) {
                    // Without this choice, the menu could be scrolled, or bounce, when all of it fits.
                    ViewThatFits(in: .vertical) {
                        status
                        VStack(spacing: 0) {
                            // What scrolls does not reach the arrow at the top.
                            Color.clear.frame(height: 0)
                                .background(Palette.panel, ignoresSafeAreaEdges: .all)
                            // The bar shows that there is more.
                            ScrollView { status }.scrollIndicatorsFlash(onAppear: true)
                        }
                    }
                    rows
                }
            }
        }
        .frame(width: 340)
        .onPaper()
    }

    /// How things are. With long messages, this can be higher than the screen.
    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 12) {
                if let more = app.moreAboutSharedProblem { HiddenDetails(more) }
                if let problem = app.problem { ProblemText(problem, isBrief: true) }
                if let problem = app.only?.problem { ProblemText(problem, isBrief: true) }
                mainButton
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 20))
            if app.hasSeveral {
                Lined(inset: 20) {
                    ForEach(app.destinations) { DestinationRow(destination: $0, open: open) }
                }
                .padding(.bottom, 6)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                DogPicture(pose: DogShow.still(for: app.dog), width: 50, color: Palette.fur)
                    .frame(height: 32)
                    .opacity(app.isDimmed ? 0.5 : 1)
                Balanced { Text(app.title).textStyle(.menuTitle) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if app.needsAttention {
                    WarningSign(size: 18).accessibilityLabel("Something needs your attention")
                }
            }
            Text(app.text).textStyle(.body)
            if let progress = app.progress {
                ProgressBar(done: progress, label: "Backup progress", isOnPanel: true)
            }
        }
        .foregroundStyle(Palette.onPanel)
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 20, trailing: 20))
        .frame(maxWidth: .infinity, alignment: .leading)
        // Also in the arrow at the top.
        .background(Palette.panel, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder private var mainButton: some View {
        if app.needsSetup {
            Button {
                open(.setup)
            } label: {
                wide("Set Up Backfetch…")
            }.buttonStyle(.primary)
        } else if app.isEmpty {
            Button {
                open(.setup)
            } label: {
                wide("Add Backup Location…")
            }.buttonStyle(.primary)
        } else if app.isTurnedOff {
            Button {
                Task { await app.turnOn() }
            } label: {
                wide("Turn Backfetch On")
            }
            .buttonStyle(.primary)
            .disabled(app.switching != nil)
            .accessibilityHint("Starts a backup, and then one every hour.")
        } else if let only = app.only, only.isRunning {
            Button {
                Task { await only.stop() }
            } label: {
                wide("Stop")
            }
            .buttonStyle(.secondary)
            .disabled(!only.canStop)
            .accessibilityHint(StopHint.text)
        } else {
            Button {
                Task { await app.backUpNow() }
            } label: {
                wide("Back Up Now")
            }
            .buttonStyle(.primary)
            .disabled(!app.canBackUp)
            .accessibilityHint(
                app.hasSeveral ? "Backs up to all locations, one after the other." : "")
        }
    }

    private func wide(_ title: LocalizedStringKey) -> some View {
        Text(title).frame(maxWidth: .infinity)
    }

    /// What is always on the screen.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if app.hasSeveral { line }
            if !app.needsSetup && !app.mayNotify {
                Button(
                    "Notifications are off, so Backfetch can only warn you here. Turn them on…",
                    action: app.mac.openNotificationSettings
                )
                .buttonStyle(MenuRow())
                .padding([.horizontal, .bottom], 8)
                line
            }
            if app.asksAboutSheet {
                SheetQuestionView(
                    sheets: app.destinations.count,
                    confirm: { Task { await app.confirmSheet() } },
                    // With several, each has a button for its own there.
                    show: app.hasSeveral ? { open(.settings) } : showSheet
                )
                .padding(EdgeInsets(top: 6, leading: 20, bottom: 18, trailing: 20))
                line
            }
            VStack(spacing: 0) {
                if let only = app.only, let title = only.detailsTitle {
                    Button(title) { open(.details(only.id)) }
                }
                if app.canCopy {
                    Button(app.hasCopied ? "Copied" : "Copy Message", action: app.copyMessage)
                }
                if !app.destinations.isEmpty {
                    // With several, there is a question first.
                    Button("Browse Backups in Finder\(app.hasSeveral ? "…" : "")") {
                        open(.browse)
                    }
                    .disabled(app.only?.switching == .removal)
                }
                if app.canOpenRestore {
                    Button {
                        open(.restore)
                    } label: {
                        HStack(spacing: 8) {
                            Text(app.restore.menuTitle)
                            if app.restore.hasUnseenProblem {
                                WarningSign(size: 14).foregroundStyle(Palette.warning)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                if let page = newVersion?.page {
                    HStack {
                        Text("New version available").textStyle(.small)
                            .foregroundStyle(Palette.secondaryText)
                        Spacer()
                        Link("Open Page", destination: page).buttonStyle(.small)
                            .accessibilityHint(
                                "Shows the new version on GitHub, where you can download it.")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 3)
                }
                if !app.needsSetup {
                    Button("Settings…") { open(.settings) }.keyboardShortcut(",")
                }
                Button("Quit Backfetch") { app.isAskingToQuit = true }.keyboardShortcut("q")
            }
            .buttonStyle(MenuRow())
            .padding([.horizontal, .bottom], 8)
        }
    }

    private var line: some View { Line().padding(.horizontal, 20).padding(.bottom, 8) }

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quit Backfetch?").textStyle(.menuTitle).accessibilityAddTraits(.isHeader)
            if let problem = app.ejectProblem {
                ProblemText(problem)
                Text(
                    "Close it there first, or the program can no longer read it. Your backups stay as they are."
                )
                .textStyle(.body)
            } else {
                Text(app.quitText).textStyle(.body)
            }
            HStack(spacing: 10) {
                Button {
                    app.cancelQuitting()
                } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .isCancelButton()
                Group {
                    if app.ejectProblem == nil {
                        Button(action: quit) { Text("Quit").frame(maxWidth: .infinity) }
                            .isDefaultButton()
                    } else {
                        // Not with the Return key, which was perhaps meant for the button before.
                        Button(action: quit) { Text("Quit Anyway").frame(maxWidth: .infinity) }
                            .buttonStyle(.primary)
                    }
                }
                .disabled(app.isEjecting)
            }
            .padding(.top, 6)
            if app.isEjecting {
                HStack(spacing: 10) {
                    Spinner().accessibilityHidden(true)
                    Text("Ejecting your backups").textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
        .padding(20)
    }
}

/// Two views, one above the other. If they are too high together, the upper one gets less than it wants.
private struct AboveFixed: Layout {
    var maxHeight: Double

    private func heights(_ width: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let wanted = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        guard wanted.count == 2 else { return wanted }
        return [min(wanted[0], max(0, maxHeight - wanted[1])), wanted[1]]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: heights(width, subviews).reduce(0, +))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: y),
                proposal: .init(width: bounds.width, height: height))
            y += height
        }
    }
}

private enum StopHint {
    static let text =
        "Stops this backup. Backups that are stored already stay."
}

/// One of several destinations: its state, and only as much more as is needed.
private struct DestinationRow: View {
    var destination: DestinationModel
    var open: (AppWindow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(destination.name).textStyle(.strong).lineLimit(1).truncationMode(.middle)
                        .help(destination.name)
                    // What is wrong stands below.
                    if !destination.needsAttention || destination.isRunning {
                        Text(destination.stateTitle).textStyle(.small)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                if destination.isRunning {
                    Button("Stop") { Task { await destination.stop() } }
                        .buttonStyle(.small).fixedSize()
                        .disabled(!destination.canStop)
                        .accessibilityLabel("Stop: \(destination.name)")
                        .accessibilityHint(StopHint.text)
                }
            }
            if destination.needsAttention { ProblemText(destination.text) }
            if let problem = destination.problem { ProblemText(problem, isBrief: true) }
            if let title = destination.detailsTitle {
                Button(title) { open(.details(destination.id)) }.buttonStyle(.small)
                    .accessibilityLabel("\(title) \(destination.name)")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }
}

/// A line that lights up under the pointer, like in a menu.
private struct MenuRow: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        var configuration: ButtonStyleConfiguration
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9)
            configuration.label
                .textStyle(.body)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                // Or a parent could make several lines as low as one.
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    if isHovered || configuration.isPressed { shape.fill(Palette.control) }
                }
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { isHovered = $0 }
        }
    }
}

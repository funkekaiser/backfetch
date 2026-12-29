import BackfetchCore
import SwiftUI

/// The windows that can be opened from the menu.
enum AppWindow: Hashable, CaseIterable {
    case setup
    case details
    case restore
    case settings
}

/// What appears below the dog in the menu bar.
struct MenuView: View {
    var places: Places
    var open: (AppWindow, Place) -> Void
    var showSheet: () -> Void
    var quit: () -> Void
    var newVersion: NewVersion?
    /// So that all of it is on the screen.
    var maxHeight = Double.infinity

    /// For what exists only once.
    private var first: AppModel { places.first }
    private var hasTwo: Bool { places.listed.count > 1 }

    var body: some View {
        Group {
            if first.isAskingToQuit {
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

    private var isSetUp: Bool { !first.needsSetup }

    /// How things are in each place. With long messages, this can be higher than the screen.
    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(places.listed, id: \.place) { model in
                PlaceStatus(model: model, setUp: { open(.setup, model.place) })
                if hasTwo {
                    let rows = ProblemRows(model: model, open: open)
                    if rows.isNeeded { rows.padding([.horizontal, .bottom], 8) }
                }
            }
        }
    }

    /// What is always on the screen.
    private var rows: some View { VStack(alignment: .leading, spacing: 0) { fixed } }

    @ViewBuilder private var fixed: some View {
        if hasTwo && first.isTurnedOff {
            TurnOnButton(model: first)
                .padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 20))
        }
        if isSetUp && !first.mayNotify {
            Button(
                "Notifications are off, so Backfetch can only warn you here. Turn them on…",
                action: first.mac.openNotificationSettings
            )
            .buttonStyle(MenuRow())
            .padding([.horizontal, .bottom], 8)
            Line().padding(.horizontal, 20).padding(.bottom, 8)
        }
        if first.asksAboutSheet {
            SheetQuestionView(
                hasTwo: hasTwo, confirm: { Task { await first.confirmSheet() } },
                // With two, each place has a button for its own there.
                show: hasTwo ? { open(.settings, .first) } : showSheet
            )
            .padding(EdgeInsets(top: 6, leading: 20, bottom: 18, trailing: 20))
            Line().padding(.horizontal, 20).padding(.bottom, 8)
        }
        if hasTwo && (!isSetUp || first.mayNotify) && !first.asksAboutSheet {
            Line().padding(.horizontal, 20).padding(.bottom, 8)
        }
        VStack(spacing: 0) {
            if !hasTwo { ProblemRows(model: first, open: open) }
            ForEach(places.restorable, id: \.place) { model in
                Button("\(model.restoreTitle)…") { open(.restore, model.place) }
            }
            if let version = newVersion?.available, let page = newVersion?.page {
                HStack {
                    Text("Version \(version) is available").textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                    Spacer()
                    Link("Open Page", destination: page).buttonStyle(.small)
                        .accessibilityHint(
                            "Shows this version on GitHub, where you can download it.")
                }
                .padding(.horizontal, 12).padding(.vertical, 3)
            }
            if isSetUp {
                Button("Settings…") { open(.settings, .first) }.keyboardShortcut(",")
            }
            Button("Quit Backfetch") { first.isAskingToQuit = true }.keyboardShortcut("q")
        }
        .buttonStyle(MenuRow())
        .padding([.horizontal, .bottom], 8)
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quit Backfetch?").textStyle(.menuTitle).accessibilityAddTraits(.isHeader)
            Text(places.first.quitText).textStyle(.body)
            HStack(spacing: 10) {
                Button {
                    places.first.isAskingToQuit = false
                } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button(action: quit) { Text("Quit").frame(maxWidth: .infinity) }
                    .isDefaultButton()
            }
            .padding(.top, 6)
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

/// How things are in one place, and the button for it.
private struct PlaceStatus: View {
    var model: AppModel
    var setUp: () -> Void

    var body: some View {
        header
        if model.name == nil || !model.isTurnedOff || model.problem != nil {
            VStack(alignment: .leading, spacing: 12) {
                if let problem = model.problem { ProblemText(problem) }
                mainButton
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 20))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let name = model.name { Text(name).textStyle(.smallMedium) }
            HStack(spacing: 14) {
                DogPicture(
                    pose: DogShow.still(for: model.dog), width: 50, color: Palette.fur
                )
                .frame(height: 32)
                .opacity(model.isTurnedOff && !model.needsAttention ? 0.5 : 1)
                Balanced { Text(model.title).textStyle(.menuTitle) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if model.needsAttention {
                    WarningSign(size: 18).accessibilityLabel("Something needs your attention")
                }
            }
            Text(model.text).textStyle(.body)
            if let progress = model.progress {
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
        if model.needsSetup {
            // Without the first place, the second one cannot be set up.
            if model.place == .first || model.state == .damagedSettings(.second) {
                Button(action: setUp) {
                    Text(model.place == .first ? "Set Up Backfetch…" : "Set Up Second Place…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
            }
        } else if model.isTurnedOff {
            // With two places, there is one button for both.
            if model.name == nil { TurnOnButton(model: model) }
        } else if case .known(.running) = model.state {
            Button {
                Task { await model.stop() }
            } label: {
                Text("Stop").frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
            .disabled(!model.canStop)
            .accessibilityLabel(label("Stop"))
            .accessibilityHint("Stops this backup. Backups that are stored already stay.")
        } else {
            Button {
                Task { await model.backUpNow() }
            } label: {
                Text("Back Up Now").frame(maxWidth: .infinity)
            }
            // At most one button leads on.
            .buttonStyle(PillButton(kind: model.name == nil ? .primary : .secondary))
            .disabled(!model.canBackUp)
            .accessibilityLabel(label("Back Up Now"))
        }
    }

    /// Says for which place a button is, if there are two.
    private func label(_ title: String) -> String {
        [title, model.name].compactMap { $0 }.joined(separator: ": ")
    }
}

private struct TurnOnButton: View {
    var model: AppModel

    var body: some View {
        Button {
            Task { await model.turnOn() }
        } label: {
            Text("Turn Backfetch On").frame(maxWidth: .infinity)
        }
        .buttonStyle(.primary)
        .disabled(model.switching != nil)
        .accessibilityHint("Starts a backup, and then one every hour.")
    }
}

/// What can be done about a problem with one place.
private struct ProblemRows: View {
    var model: AppModel
    var open: (AppWindow, Place) -> Void

    private var canCopy: Bool {
        model.needsAttention && !model.needsSetup || model.problem != nil
    }
    var isNeeded: Bool { model.isDamaged || model.hasMissedFiles || canCopy }

    var body: some View {
        VStack(spacing: 0) {
            if model.isDamaged {
                Button("Show Details…") { open(.details, model.place) }
            } else if model.hasMissedFiles {
                Button("Show Missed Files…") { open(.details, model.place) }
            }
            if canCopy {
                Button(model.hasCopied ? "Copied" : "Copy Message", action: model.copyMessage)
            }
        }
        .buttonStyle(MenuRow())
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

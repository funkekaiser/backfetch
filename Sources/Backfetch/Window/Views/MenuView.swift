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
    var model: AppModel
    var open: (AppWindow) -> Void
    var showSheet: () -> Void
    var quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isAskingToQuit { question } else { menu }
        }
        .frame(width: 340)
        .onPaper()
    }

    private var isSetUp: Bool { !model.needsSetup }

    @ViewBuilder private var menu: some View {
        header
        VStack(alignment: .leading, spacing: 12) {
            if let problem = model.problem { ProblemText(problem) }
            mainButton
        }
        .padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 20))
        if isSetUp && !model.mayNotify {
            Button(
                "Notifications are off, so Backfetch can only warn you here. Turn them on…",
                action: model.mac.openNotificationSettings
            )
            .buttonStyle(MenuRow())
            .padding([.horizontal, .bottom], 8)
            Line().padding(.horizontal, 20).padding(.bottom, 8)
        }
        if model.asksAboutSheet {
            SheetQuestionView(confirm: { Task { await model.confirmSheet() } }, show: showSheet)
                .padding(EdgeInsets(top: 6, leading: 20, bottom: 18, trailing: 20))
            Line().padding(.horizontal, 20).padding(.bottom, 8)
        }
        VStack(spacing: 0) {
            if model.isDamaged {
                row("Show Details…") { open(.details) }
            } else if model.hasMissedFiles {
                row("Show Missed Files…") { open(.details) }
            }
            if model.needsAttention && isSetUp || model.problem != nil {
                row(model.hasCopied ? "Copied" : "Copy Message", action: model.copyMessage)
            }
            if model.canOpenRestore {
                row("Restore…") { open(.restore) }
            }
            if isSetUp {
                row("Settings…") { open(.settings) }.keyboardShortcut(",")
            }
            row("Quit Backfetch") { model.isAskingToQuit = true }.keyboardShortcut("q")
        }
        .padding([.horizontal, .bottom], 8)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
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
        if !isSetUp {
            Button {
                open(.setup)
            } label: {
                Text("Set Up Backfetch…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
        } else if model.isTurnedOff {
            Button {
                Task { await model.turnOn() }
            } label: {
                Text("Turn Backfetch On").frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .disabled(model.switching != nil)
            .accessibilityHint("Starts a backup, and then one every hour.")
        } else if case .known(.running) = model.state {
            Button {
                Task { await model.stop() }
            } label: {
                Text("Stop").frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
            .disabled(!model.canStop)
            .accessibilityHint("Stops this backup. Backups that are stored already stay.")
        } else {
            Button {
                Task { await model.backUpNow() }
            } label: {
                Text("Back Up Now").frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .disabled(!model.canBackUp)
        }
    }

    private func row(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(MenuRow())
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quit Backfetch?").textStyle(.menuTitle).accessibilityAddTraits(.isHeader)
            Text(model.quitText).textStyle(.body)
            HStack(spacing: 10) {
                Button {
                    model.isAskingToQuit = false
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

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
        .frame(width: 330)
        .tint(Palette.plum)
    }

    private var isSetUp: Bool { !model.needsSetup }

    @ViewBuilder private var menu: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(model.text).fixedSize(horizontal: false, vertical: true)
            if let progress = model.progress {
                ProgressBar(done: progress, label: "Backup progress")
            }
            if let problem = model.problem { ProblemText(problem) }
            mainButton
        }
        .padding(16)
        Divider()
        if isSetUp && !model.mayNotify {
            Button(action: model.mac.openNotificationSettings) {
                Label(
                    "Notifications are off, so Backfetch can only warn you here. Turn them on…",
                    systemImage: "bell.slash"
                )
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(MenuRow())
            .padding(6)
            Divider()
        }
        if model.asksAboutSheet {
            SheetQuestionView(confirm: { Task { await model.confirmSheet() } }, show: showSheet)
            Divider()
        }
        VStack(spacing: 0) {
            if model.isDamaged {
                row("Show Details…", "exclamationmark.circle") { open(.details) }
            } else if model.hasMissedFiles {
                row("Show Missed Files…", "exclamationmark.circle") { open(.details) }
            }
            if model.needsAttention && isSetUp || model.problem != nil {
                row(
                    model.hasCopied ? "Copied" : "Copy Message", "doc.on.doc",
                    action: model.copyMessage)
            }
            if model.canOpenRestore {
                row("Restore…", "arrow.uturn.backward") { open(.restore) }
            }
            if isSetUp {
                row("Settings…", "gearshape") { open(.settings) }
                    .keyboardShortcut(",")
            }
            row("Quit Backfetch", "power") { model.isAskingToQuit = true }
                .keyboardShortcut("q")
        }
        .padding(6)
    }

    private var header: some View {
        HStack(spacing: 12) {
            DogPicture(pose: DogShow.still(for: model.dog), width: 42)
                .opacity(model.isTurnedOff && !model.needsAttention ? 0.4 : 1)
            Text(model.title).font(.heading)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if model.needsAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(Palette.warning)
                    .accessibilityLabel("Something needs your attention")
            }
        }
    }

    @ViewBuilder private var mainButton: some View {
        if !isSetUp {
            Button {
                open(.setup)
            } label: {
                Text("Set Up Backfetch…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        } else if model.isTurnedOff {
            Button {
                Task { await model.turnOn() }
            } label: {
                Text("Turn Backfetch On").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(model.switching != nil)
            .accessibilityHint("Starts a backup, and then one every hour.")
        } else if case .known(.running) = model.state {
            Button {
                Task { await model.stop() }
            } label: {
                Text("Stop").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .disabled(!model.canStop)
            .accessibilityHint("Stops this backup. Backups that are stored already stay.")
        } else {
            Button {
                Task { await model.backUpNow() }
            } label: {
                Text("Back Up Now").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!model.canBackUp)
        }
    }

    private func row(
        _ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }.buttonStyle(MenuRow())
    }

    @ViewBuilder private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quit Backfetch?").font(.heading).accessibilityAddTraits(.isHeader)
            Text(model.quitText).fixedSize(
                horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.isAskingToQuit = false }.keyboardShortcut(.cancelAction)
                Button("Quit", action: quit).isDefaultButton()
            }
        }
        .padding(16)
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
            configuration.label
                .labelStyle(MenuLabel())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(
                    isHovered || configuration.isPressed ? Palette.band : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }

    /// With symbols in one column, whatever their width.
    private struct MenuLabel: LabelStyle {
        func makeBody(configuration: LabelStyleConfiguration) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                configuration.icon.foregroundStyle(Palette.plumText).frame(width: 20)
                configuration.title
            }
        }
    }
}

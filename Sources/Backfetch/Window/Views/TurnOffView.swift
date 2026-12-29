import SwiftUI

/// The end of the settings: turning Backfetch off and on again, and what is there to know about this app.
struct TurnOffSection: View {
    var app: AppModel
    @State private var isAsking = false
    @State private var isShowingCredits = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LinedGroup {
                if app.isTurnedOff {
                    GroupLine(
                        "Backfetch is turned off",
                        detail:
                            "No backups are being made. Your stored backups stay where they are."
                    ) {
                        Button("Turn On") { Task { await app.turnOn() } }
                            .buttonStyle(.small)
                            .disabled(app.switching != nil)
                            .accessibilityLabel("Turn Backfetch on")
                    }
                } else {
                    GroupLine(
                        "Stop making backups", detail: "You can turn it on again at any time."
                    ) {
                        Button("Turn Backfetch Off…") { isAsking = true }
                            .buttonStyle(.small).disabled(!app.canTurnOff)
                    }
                }
                if let problem = app.problem ?? app.jobProblem {
                    ProblemText(problem).padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
            HStack(spacing: 18) {
                Text(AppVersion.text).textStyle(.small).foregroundStyle(Palette.secondaryText)
                    .textSelection(.enabled)
                Spacer()
                Button("Credits and Licences") { isShowingCredits = true }
                if let page = AppVersion.privacyNotice() { Link("Privacy", destination: page) }
            }
            .buttonStyle(.textLink)
            .sheet(isPresented: $isShowingCredits) {
                CreditsView { isShowingCredits = false }
            }
        }
        .sheet(isPresented: $isAsking) { TurnOffView(app: app) { isAsking = false } }
    }
}

/// Says what turning off means before anything is changed.
struct TurnOffView: View {
    var app: AppModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Turn Backfetch off?").textStyle(.title).accessibilityAddTraits(.isHeader)
            Notes(
                "No more backups are made until you turn it on again. If one is running, it is stopped.",
                "Backfetch no longer opens at login, and no longer warns you.",
                "Your backups stay where they are. Your settings and the recovery key stay on this Mac.",
                "If you want to delete the app, turn it off first. Then quit it in its menu and move it from the Applications folder to the Trash. Keep your recovery sheet: it says how to restore your files on any Mac.",
                color: Palette.text)
            HStack(spacing: 10) {
                if app.switching != nil {
                    Spinner().accessibilityHidden(true)
                    Text("Turning off. This can take a minute.").textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                }
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Turn Off") {
                    Task {
                        await app.turnOff()
                        close()
                    }
                }
                .isDefaultButton()
            }
            .disabled(app.switching != nil)
        }
        .dialog(width: 540)
    }
}

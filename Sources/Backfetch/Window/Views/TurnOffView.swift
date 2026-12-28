import SwiftUI

/// The end of the settings: turning Backfetch off, and on again.
struct TurnOffSection: View {
    var app: AppModel
    @State private var isAsking = false

    var body: some View {
        Section {
            if app.isTurnedOff {
                LabeledContent {
                    Button("Turn On") { Task { await app.turnOn() } }
                        .disabled(app.switching != nil)
                        .accessibilityLabel("Turn Backfetch on")
                } label: {
                    Text("Backfetch is turned off")
                    Text("No backups are being made. Your stored backups stay where they are.")
                }
            } else {
                LabeledContent {
                    Button("Turn Backfetch Off…") { isAsking = true }.disabled(!app.canTurnOff)
                } label: {
                    Text("Stop making backups")
                    Text("You can turn it on again at any time.")
                }
            }
            if let problem = app.problem ?? app.jobProblem { ProblemText(problem) }
        } footer: {
            Text(AppVersion.text).textSelection(.enabled)
        }
        .sheet(isPresented: $isAsking) { TurnOffView(app: app) { isAsking = false } }
    }
}

/// Says what turning off means before anything is changed.
struct TurnOffView: View {
    var app: AppModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Turn Backfetch off?").font(.heading).accessibilityAddTraits(.isHeader)
            Point(
                "moon.zzz",
                "No more backups are made until you turn it on again. If one is running, it is stopped."
            )
            Point("bell.slash", "Backfetch no longer opens at login, and no longer warns you.")
            Point(
                "externaldrive",
                "Your backups stay where they are. Your settings and the recovery key stay on this Mac."
            )
            Point(
                "trash",
                "If you want to delete the app, turn it off first. Then quit it in its menu and move it from the Applications folder to the Trash. Keep your recovery sheet: it says how to restore your files on any Mac."
            )
            HStack {
                if app.switching != nil {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Turning off. This can take a minute.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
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
        .padding(20)
        .frame(width: 480)
        .tint(Palette.plum)
    }
}

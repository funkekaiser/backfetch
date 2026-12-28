#if DEBUG
    import SwiftUI

    /// The parts of the windows in all their states, for `make screenshots`.
    struct ComponentSheet: View {
        var hasFile: Bool
        @State private var kind = 0
        @State private var name = "Backfetch"
        @State private var key = ""
        @State private var isOn = true
        @State private var isOff = false

        var body: some View {
            PanelWindow(
                title: "Set Up Backfetch",
                heading: hasFile ? "Where should your backups go?" : "Do you have the sheet?",
                note: hasFile ? nil : "Restore from an existing backup",
                step: (hasFile ? 1 : 5, 5), dogHasFile: hasFile
            ) {
                if hasFile { disk } else { others }
            } footer: {
                Button(hasFile ? "Restore from an Existing Backup…" : "Back") {}
                    .buttonStyle(.secondary)
                Spacer()
                Button("Continue") {}.isDefaultButton().disabled(!hasFile)
            }
            .frame(width: 820, height: 640)
        }

        @ViewBuilder private var disk: some View {
            SegmentedChoice(
                "Backups go to", selection: $kind,
                options: [(0, "Disk"), (1, "Server (SFTP)"), (2, "Cloud storage (S3)")])
            Text(
                "Choose a disk that you connect to this Mac, for example with USB. Backfetch makes a folder of its own on it."
            )
            .textStyle(.body)
            LinedGroup {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.fill").font(.system(size: 18))
                        .foregroundStyle(Palette.accent)
                    Text("/Volumes/Backup Disk").textStyle(.body)
                    Spacer()
                    Button("Choose Disk…") {}.buttonStyle(.small)
                }
                .padding(.horizontal, 16).frame(minHeight: 56)
            }
            HStack(spacing: 12) {
                Text("Name of the folder").textStyle(.body)
                InputField("Name of the folder", text: $name)
            }
            Notes(
                "Your backups are encrypted. Nobody can read them without your recovery key.",
                "Other files on the disk are not touched.")
        }

        @ViewBuilder private var others: some View {
            ProblemText("Group 1 is not the same as on the sheet. Please compare it.")
            InputField(
                "Recovery key", text: $key, placeholder: "From your recovery sheet",
                style: .code(14, lineHeight: 20))
            LinedGroup {
                GroupLine("Recovery sheet") {
                    Button("Show or Print…") {}.buttonStyle(.small)
                }
                GroupLine(
                    "Recovery key",
                    detail: "Only needed if Backfetch says that it cannot read the key."
                ) {
                    Button("Enter Again…") {}.buttonStyle(.small).disabled(true)
                }
                ForEach([$isOn, $isOff], id: \.wrappedValue) { value in
                    Toggle(isOn: value) {
                        LineText("Open at login", detail: "So that Backfetch can warn you.")
                    }
                    .toggleStyle(.backfetch)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
            ProgressBar(done: 0.6, label: "Progress")
            Button("What is never backed up?") {}.buttonStyle(.textLink)
        }
    }
#endif

import BackfetchCore
import SwiftUI

/// The settings window.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    /// For the first place.
    var app: AppModel
    /// The settings of the second place, for which there may be none yet.
    var second: SettingsModel?
    var changePlace: (Place) -> Void
    /// Pictures show all of it. On the screen it scrolls.
    var height = 823.0
    @State private var selected: Set<String> = []
    @State private var isShowingNeverBackedUp = false

    var body: some View {
        VStack(spacing: 0) {
            // Above the settings, where it is visible however far they are scrolled.
            ForEach(problems, id: \.self) { problem in
                ProblemText(problem).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.vertical, 12)
            }
            if model.isAskingForFolders {
                HStack(spacing: 12) {
                    Text("Please answer the questions of macOS about your folders.")
                        .textStyle(.body).frame(maxWidth: .infinity, alignment: .leading)
                    Spinner().accessibilityLabel("Please wait")
                    Button("Cancel", action: model.stopAsking).buttonStyle(.small)
                }
                .padding(.horizontal, 28).padding(.vertical, 12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 28) { sections }
                    .padding(EdgeInsets(top: 12, leading: 28, bottom: 28, trailing: 28))
                    // Not the scroll view, so that everything can be read meanwhile.
                    .disabled(model.isBusy || second?.isBusy == true)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .inWindowFrame(title: AppWindow.settings.title)
        .frame(width: 580)
        .frame(minHeight: 400, idealHeight: height, maxHeight: .infinity)
        // SwiftUI can run this again while the window is open, and that would remove a problem from it.
        .task { if model.settings == nil { await model.load() } }
        .sheet(isPresented: $isShowingNeverBackedUp) {
            NeverBackedUpView(model: model) { isShowingNeverBackedUp = false }
        }
    }

    /// The model and the settings of the second place, if there is one.
    private var secondPlace: (app: AppModel, settings: SettingsModel)? {
        guard let other = app.other, let second, other.isListed else { return nil }
        return (other, second)
    }

    private var problems: [String] {
        [(app, model), secondPlace.map { ($0.app, $0.settings) }].compactMap { $0 }
            .filter { !$0.1.isEnteringKeys && $0.1.newSizeLimit == nil }
            .compactMap { app, settings in settings.problem.map(app.withName) }
    }

    private var scope: Binding<Selection.Scope> {
        Binding(get: { model.scope }, set: { new in Task { await model.setScope(new) } })
    }

    @ViewBuilder private var sections: some View {
        section("What is backed up") {
            LinedGroup {
                GroupLine("Back up") {
                    MenuChoice(
                        "Back up", selection: scope,
                        options: Selection.Scope.allCases.map { (value: $0, title: $0.title) })
                }
                Text(model.scope.explanation).textStyle(.small)
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                if model.scope == .everything {
                    GroupLine("Full Disk Access") {
                        Button("Open System Settings", action: model.mac.openFullDiskAccess)
                            .buttonStyle(.small)
                    }
                }
            }
        }
        section("Leave out") {
            LinedGroup {
                list
                listButtons
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                Task { await model.leaveOut(files) }
                return !files.isEmpty
            }
            Text(
                "What is in this list is not backed up. A change counts from the next backup on. Older backups keep what is in them."
            )
            .textStyle(.small).foregroundStyle(Palette.secondaryText)
            Button("What is never backed up?") { isShowingNeverBackedUp = true }
                .buttonStyle(.textLink)
        }
        section(app.name.map { "Backups: \($0)" } ?? "Backups") {
            LinedGroup {
                PlaceLines(model: model, name: app.name) { changePlace(.first) }
                if secondPlace == nil {
                    GroupLine(
                        "Second place",
                        detail: "Protects your files if this place is lost."
                    ) {
                        Button("Add…") { changePlace(.second) }.buttonStyle(.small)
                            .disabled(app.needsSetup || app.isTurnedOff)
                            .accessibilityLabel("Add a second place for the backups")
                    }
                }
            }
        }
        if let secondPlace {
            section("Backups: \(secondPlace.app.name ?? "")") {
                LinedGroup {
                    PlaceLines(model: secondPlace.settings, name: secondPlace.app.name) {
                        changePlace(.second)
                    }
                    RemovePlaceLine(app: secondPlace.app)
                }
            }
            // Not before there is one, and not again when the window is only redrawn.
            .task {
                if secondPlace.settings.settings == nil { await secondPlace.settings.load() }
            }
        }
        LinedGroup {
            Toggle(
                isOn: Binding(
                    get: { model.opensAtLogin },
                    set: { new in Task { await model.setOpensAtLogin(new) } })
            ) {
                LineText(
                    "Open at login",
                    detail: "So that Backfetch can warn you. Backups also run without it.")
            }
            .toggleStyle(.backfetch)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .disabled(app.isTurnedOff)
        }
        TurnOffSection(app: app)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View)
        -> some View
    {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).textStyle(.sectionTitle).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    // MARK: Leaving out

    private static let rowHeight = 34.0

    @ViewBuilder private var list: some View {
        if model.leftOut.isEmpty {
            Text("Nothing is left out. Drop a folder here, or click +.").textStyle(.small)
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, 16).padding(.vertical, 12)
        } else {
            List(model.leftOut, id: \.self, selection: $selected) { path in
                HStack(spacing: 10) {
                    FileSymbol(size: 18)
                    Text(model.mac.short(path)).textStyle(.body)
                        .lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 8)
                .frame(height: Self.rowHeight)
                .listRow(isSelected: selected.contains(path), on: Palette.card)
                .help(model.mac.short(path))
            }
            .plainList()
            .padding(.horizontal, 8)
            // Of more than eight, half a row shows that the list goes on.
            .frame(
                height: Self.rowHeight
                    * (model.leftOut.count > 8 ? 7.5 : Double(model.leftOut.count))
            )
            .padding(.vertical, 6)
            .accessibilityLabel("Files and folders that are left out")
        }
    }

    private var listButtons: some View {
        HStack(spacing: 8) {
            Button {
                Task { await model.pickItemsToLeaveOut() }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Leave out a file or folder")
            .help("Leave out a file or folder")
            Button {
                let paths = selected
                selected = []
                Task { await model.include(paths) }
            } label: {
                Image(systemName: "minus")
            }
            .disabled(selected.isEmpty)
            .accessibilityLabel("Back up the selected ones again")
            .help("Back up the selected ones again")
        }
        .buttonStyle(.round)
        .padding(.horizontal, 16).padding(.vertical, 9)
    }
}

extension Selection.Scope {
    /// As the user sees it.
    var title: String {
        switch self {
        case .myFiles: "My files"
        case .everything: "Everything"
        }
    }

    /// What is in it.
    var explanation: String {
        switch self {
        case .myFiles:
            """
            Your whole home folder: Desktop, Documents, Pictures, all of iCloud Drive and more. Not included \
            are Mail, Messages, Safari and other data that apps keep for themselves.
            """
        case .everything:
            """
            Your whole home folder, also with Mail, Messages, Safari and the data of all apps. For this, macOS \
            wants you to give Backfetch “Full Disk Access”.
            """
        }
    }
}

/// The built-in exclusions and the gaps.
struct NeverBackedUpView: View {
    var model: SettingsModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
            Button("Done", action: close).isDefaultButton()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(EdgeInsets(top: 18, leading: 28, bottom: 28, trailing: 28))
        }
        // The button must be on the screen, however small that is.
        .frame(width: 540, height: min(705, (NSScreen.main?.visibleFrame.height ?? 800) - 40))
        .onPaper()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("What is never backed up?").textStyle(.title).accessibilityAddTraits(.isHeader)
            section("Not possible yet") {
                Notes(
                    [
                        "Other disks, and folders outside your home folder.",
                        "Photos that are only in iCloud. Photos on this Mac are backed up.",
                    ]
                        + (model.scope == .everything
                            ? []
                            : [
                                "Mail, Messages, Safari and other data that apps keep in the Library folder."
                            ]),
                    color: Palette.text)
            }
            section("Left out on purpose") {
                Lined {
                    ForEach(model.builtIn, id: \.reason) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.reason).textStyle(.body)
                            Text(group.paths.joined(separator: "\n"))
                                .textStyle(.code(13, lineHeight: 19))
                                .foregroundStyle(Palette.secondaryText)
                        }
                        .padding(.vertical, 10)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 28, leading: 28, bottom: 0, trailing: 28))
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View)
        -> some View
    {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).textStyle(.sectionTitle).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

import BackfetchCore
import SwiftUI

/// The settings window.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    var app: AppModel
    /// The settings of the chosen destination.
    @Bindable var choice: DestinationChoice
    /// Begins the setup of another destination.
    var add: () -> Void
    /// Pictures show all of it. On the screen it scrolls.
    var height = 823.0
    @State private var selected: Set<String> = []
    @State private var isShowingNeverBackedUp = false
    /// The destination that the user is asked about.
    @State private var removed: DestinationModel?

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
                    .disabled(model.isBusy)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .inWindowFrame(title: AppWindow.settings.title)
        .frame(width: 580)
        .frame(minHeight: 400, idealHeight: height, maxHeight: .infinity)
        // SwiftUI can run this again while the window is open, and that would remove a problem from it.
        .task { if model.settings == nil { await model.load() } }
        // One that was just added or removed.
        .onChange(of: app.destinations.map(\.id), initial: true) { choice.update(app) }
        .sheet(isPresented: $isShowingNeverBackedUp) {
            NeverBackedUpView(model: model) { isShowingNeverBackedUp = false }
        }
        .sheet(item: $removed) { destination in
            RemoveDestinationView(app: app, destination: destination) { removed = nil }
        }
        .sheet(
            isPresented: Binding(
                get: { model.isEnteringKey }, set: { if !$0 { model.forgetKey() } })
        ) {
            KeyView(model: model, app: app)
        }
    }

    private var problems: [String] {
        var problems: [String] = []
        if let problem = model.problem, !model.isEnteringKey { problems.append(problem) }
        if let chosen = choice.settings, let problem = chosen.problem,
            !chosen.isEnteringLogin, chosen.newSizeLimit == nil
        {
            problems.append(
                app.hasSeveral ? "\(chosen.destination.name): \(problem)" : problem)
        }
        return problems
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
        section("Backup locations") {
            LinedGroup {
                destinations
                destinationButtons
            }
            Text(
                "Backfetch backs up to one after the other. With a second location, your files are safe even if the first one is lost."
            )
            .textStyle(.small).foregroundStyle(Palette.secondaryText)
            if let chosen = choice.settings {
                DestinationDetails(model: chosen).id(chosen.id).padding(.top, 8)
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
            GroupLine(
                "Recovery key",
                detail:
                    "The same for all backup locations. Only needed if Backfetch says that it cannot read the key."
            ) {
                Button("Enter Again…") { model.isEnteringKey = true }.buttonStyle(.small)
                    .disabled(app.destinations.isEmpty)
                    .accessibilityLabel("Enter the recovery key again")
            }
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

    // MARK: Destinations

    private static let destinationHeight = 54.0

    @ViewBuilder private var destinations: some View {
        if app.destinations.isEmpty {
            ProblemText("Nothing is being backed up. Click + to add a backup location.")
                .padding(.horizontal, 16).padding(.vertical, 12)
        } else {
            List(app.destinations, selection: $choice.id) { destination in
                DestinationLine(destination: destination)
                    .padding(.horizontal, 8)
                    .frame(height: Self.destinationHeight)
                    .listRow(isSelected: choice.id == destination.id, on: Palette.card)
            }
            .plainList()
            .padding(.horizontal, 8)
            // Of more than six, half a row shows that the list goes on.
            .frame(
                height: Self.destinationHeight
                    * (app.destinations.count > 6 ? 5.5 : Double(app.destinations.count))
            )
            .padding(.vertical, 6)
            .accessibilityLabel("Backup locations")
            .onChange(of: choice.id) { choice.update(app) }
        }
    }

    private var destinationButtons: some View {
        HStack(spacing: 8) {
            Button(action: add) { Image(systemName: "plus") }
                .disabled(!app.canAdd)
                .accessibilityLabel("Add a backup location")
                .help(
                    app.isTurnedOff
                        ? "Turn Backfetch on to add a backup location" : "Add a backup location")
            Button {
                removed = choice.settings?.destination
            } label: {
                Image(systemName: "minus")
            }
            .disabled(choice.settings.map { !app.canRemove($0.destination) } ?? true)
            .accessibilityLabel("Remove the selected backup location")
            .help(app.removeHelp(choice.settings?.destination))
            if app.hasSeveral, choice.id == nil {
                Text("Click a location to see its details.").textStyle(.small)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .buttonStyle(.round)
        .padding(.horizontal, 16).padding(.vertical, 9)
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

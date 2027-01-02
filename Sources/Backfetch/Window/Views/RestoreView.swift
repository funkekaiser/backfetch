import BackfetchCore
import SwiftUI

/// Whose backups the restore window shows.
struct RestoreSource {
    /// Nil for other backups than those of this Mac.
    var name: String?
    /// Whether the last check has found damage there.
    var isDamaged = false
    /// Whether the name is needed to tell several apart.
    var isOneOfSeveral = false
    /// Goes back to the question from which destination to restore, where other backups can be opened too. Nil if these
    /// are such backups.
    var chooseAnother: (@MainActor () -> Void)?

    var shownName: String? { isOneOfSeveral ? name : nil }
}

/// The button that goes back to the question from which destination to restore.
struct ChooseAnotherButton: View {
    var source: RestoreSource

    var body: some View {
        if let choose = source.chooseAnother {
            Button("Choose Another…", action: choose).buttonStyle(.small)
                .accessibilityLabel("Choose another backup location")
        }
    }
}

/// The content of the restore window: the question from which destination, if there are several, or the backups.
struct RestoreWindow: View {
    var app: AppModel
    /// Asks where other backups are than those of this Mac.
    var openExisting: () -> Void = {}

    private var choice: RestoreChoice { app.restore }

    var body: some View {
        if let model = choice.model {
            RestoreView(model: model, source: source, reminder: app.setupReminder)
                // Another one begins afresh.
                .id(ObjectIdentifier(model))
        } else {
            question
                .frame(
                    minWidth: 760, idealWidth: 820, maxWidth: .infinity, minHeight: 480,
                    idealHeight: 580, maxHeight: .infinity
                )
                // If only one is left, there is nothing to choose any more.
                .onChange(of: app.destinations.map(\.id)) { choice.open(app.destinations) }
        }
    }

    private var source: RestoreSource {
        var source = RestoreSource(name: choice.source?.name)
        source.isDamaged = choice.source?.isDamaged == true
        if !choice.isForOthers {
            source.isOneOfSeveral = app.hasSeveral
            source.chooseAnother = { choice.chooseAgain() }
        }
        return source
    }

    private var question: some View {
        PanelWindow(
            title: AppWindow.restore.title,
            heading: choice.item == nil
                ? "Where do you want to restore from?" : "Where should Backfetch look?",
            content: {
                if let item = choice.item {
                    Text(
                        "Backfetch looks for earlier versions of “\((item.path as NSString).lastPathComponent)” in the location that you choose. If it is not there, you can choose another one."
                    )
                    .textStyle(.body)
                } else {
                    Text("Each location has backups of its own.").textStyle(.body)
                }
                if app.destinations.isEmpty {
                    ProblemText("There is no backup location to restore from.")
                }
                SourceCards(destinations: app.destinations, choose: choice.choose)
            },
            footer: {
                // For example from a location that was removed.
                Button("Restore from an Existing Backup…", action: openExisting)
                    .buttonStyle(.secondary)
                Spacer(minLength: 0)
            })
    }
}

/// The choice from which destination to restore, or whose backups to browse.
struct SourceCards: View {
    var destinations: [DestinationModel]
    var choose: @MainActor (DestinationModel) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(destinations) { destination in
                Button {
                    choose(destination)
                } label: {
                    SourceLine(destination: destination)
                }
                .buttonStyle(CardButton())
                .disabled(destination.switching == .removal)
            }
        }
    }
}

/// A destination with the date of the last complete backup.
private struct SourceLine: View {
    var destination: DestinationModel

    var body: some View {
        HStack(spacing: 12) {
            DestinationSymbol(destination: destination.saved.destination)
            VStack(alignment: .leading, spacing: 0) {
                Text(destination.name).textStyle(.strong).lineLimit(1).truncationMode(.middle)
                Text(date).textStyle(.small).foregroundStyle(Palette.secondaryText)
                if let problem = destination.problemTitle {
                    HStack(spacing: 6) {
                        WarningSign(size: 12).accessibilityHidden(true)
                        Text(problem).textStyle(.small)
                    }
                    .foregroundStyle(Palette.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.border).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private var date: String {
        guard let status = destination.state.status else {
            return "Last complete backup: not known"
        }
        guard let last = status.lastComplete else { return "No complete backup yet" }
        return
            "Last complete backup: \(last.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// The restore window: backups on the left, what is in one on the right.
struct RestoreView: View {
    @Bindable var model: RestoreModel
    var source = RestoreSource()
    /// What else to do after a restore, if this Mac is not being backed up.
    var reminder: String?

    var body: some View {
        Group {
            switch model.work {
            case .none:
                if let versions = model.versions {
                    VersionsView(model: versions, restore: model, source: source)
                } else {
                    browser
                }
            case .running(let progress): running(progress)
            case .done(let result, let folder): done(result, folder)
            case .stopped(let folder): stopped(folder)
            case .failed(let reason, let folder): failed(reason, folder)
            }
        }
        .frame(
            minWidth: 760, idealWidth: 820, maxWidth: .infinity, minHeight: 480, idealHeight: 580,
            maxHeight: .infinity
        )
        .task { if model.snapshots == nil { await model.load() } }
    }

    // MARK: Looking around

    private var browser: some View {
        SideListWindow(title: AppWindow.restore.title) {
            if source.chooseAnother != nil {
                VStack(alignment: .leading, spacing: 8) {
                    NameNote("From", source.shownName)
                    ChooseAnotherButton(source: source)
                }
                .padding(.horizontal, 20).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let snapshots = model.snapshots, !snapshots.isEmpty { backups(snapshots) }
        } content: {
            if let snapshots = model.snapshots, !snapshots.isEmpty {
                files
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    if let problem = model.problem {
                        ProblemText(problem)
                        Button("Try Again") { Task { await model.load() } }
                            .buttonStyle(.secondary)
                    } else if model.snapshots == nil {
                        waiting("Reading the list of backups")
                    } else {
                        Text(
                            source.name.map { "There are no backups on “\($0)” yet." }
                                ?? "There are no backups yet."
                        )
                        .textStyle(.body)
                    }
                }
                .padding(.horizontal, 28).padding(.top, 52)
            }
        }
    }

    private func waiting(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Spinner().accessibilityHidden(true)
            Text(text).textStyle(.body)
        }
    }

    private func backups(_ snapshots: [Snapshot]) -> some View {
        List(
            snapshots, id: \.id,
            selection: Binding(
                get: { model.snapshot?.id },
                set: { id in
                    guard let new = snapshots.first(where: { $0.id == id }) else { return }
                    Task { await model.open(new) }
                })
        ) { snapshot in
            let isSelected = snapshot.id == model.snapshot?.id
            VStack(alignment: .leading, spacing: 0) {
                Text(snapshot.time.formatted(date: .abbreviated, time: .shortened))
                    .textStyle(isSelected ? .strong : .body)
                if snapshot.isComplete {
                    Text("Complete").textStyle(.small)
                        .foregroundStyle(isSelected ? Palette.text : Palette.secondaryText)
                } else {
                    HStack(spacing: 6) {
                        WarningSign(size: 12).foregroundStyle(Palette.warning)
                            .accessibilityHidden(true)
                        Text("Incomplete").textStyle(.small)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .listRow(isSelected: isSelected, on: Palette.card)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
        }
        .plainList()
        .padding(.horizontal, 8).padding(.top, 12)
        .accessibilityLabel("Backups")
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                heading
                if model.isItemOutside { ProblemText(model.outsideText(source: source.name)) }
                if model.item?.isFolder == true, model.items != nil, !model.isItemOutside {
                    Text("Looking for something you deleted? Choose an older backup.")
                        .textStyle(.small).foregroundStyle(Palette.secondaryText)
                }
                if let problem = model.listProblem {
                    ProblemText(problem)
                } else if source.isDamaged {
                    ProblemText(
                        "The last check found damage in these backups. If a file cannot be restored, try an older backup or "
                            + "another location.")
                }
                if let snapshot = model.snapshot, !snapshot.isComplete {
                    ProblemText(
                        "This backup is incomplete. Something you look for may be missing here but be in another one."
                    )
                }
            }
            .padding(EdgeInsets(top: 18, leading: 28, bottom: 10, trailing: 28))
            list.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 12) {
                if model.items != nil, let problem = model.problem { ProblemText(problem) }
                HStack(spacing: 20) {
                    Text("Files come back into a new folder. Nothing is overwritten.")
                        .textStyle(.small).foregroundStyle(Palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(restoreTitle, action: model.pickPlaceAndRestore)
                        .buttonStyle(.primary).fixedSize().disabled(!model.canRestore)
                }
            }
            .padding(EdgeInsets(top: 12, leading: 28, bottom: 20, trailing: 28))
        }
    }

    private var restoreTitle: String {
        switch model.selected.count {
        case 0: "Restore This Folder…"
        case 1: "Restore 1 Item…"
        default: "Restore \(model.selected.count) Items…"
        }
    }

    /// The folder on the screen, with the way to it above.
    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.trail.count > 1 { trail }
            HStack(spacing: 12) {
                Text(model.name(of: model.folder)).textStyle(.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if model.canShowVersions {
                    Button("Show All Versions", action: model.showVersions)
                        .buttonStyle(.small).fixedSize()
                }
            }
        }
        .background {
            Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
        }
    }

    private var trail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.trail.dropLast(), id: \.self) { folder in
                    Button(model.name(of: folder)) { Task { await model.open(folder: folder) } }
                        .buttonStyle(.textLink)
                    chevron
                }
            }
        }
        .defaultScrollAnchor(.trailing, for: .initialOffset)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Palette.border).frame(width: 12).accessibilityHidden(true)
    }

    @ViewBuilder private var list: some View {
        if let items = model.items {
            if items.isEmpty {
                Text("This folder is empty.").textStyle(.body)
                    .foregroundStyle(Palette.secondaryText).padding(.horizontal, 28)
            } else {
                List(items, id: \.path, selection: $model.selected) { item in
                    row(item, isLast: item.path == items.last?.path)
                }
                .plainList()
                .contextMenu(forSelectionType: String.self) { _ in
                } primaryAction: { paths in
                    guard let path = paths.first, paths.count == 1,
                        items.contains(where: { $0.path == path && $0.kind == .folder })
                    else { return }
                    Task { await model.open(folder: path) }
                }
                .padding(.horizontal, 16)
                .accessibilityLabel("Files in this backup")
            }
        } else if model.isFolderMissing {
            Text(model.missingFolderText(source: source.name)).textStyle(.body)
                .padding(.horizontal, 28)
        } else if let problem = model.problem {
            VStack(alignment: .leading, spacing: 18) {
                ProblemText(problem)
                Button("Try Again") { Task { await model.open(folder: model.folder) } }
                    .buttonStyle(.secondary)
            }
            .padding(.horizontal, 28)
        } else {
            waiting("Reading the folder").padding(.horizontal, 28)
        }
    }

    private func row(_ item: BackedUpItem, isLast: Bool) -> some View {
        let isSelected = model.selected.contains(item.path)
        let detail = isSelected ? Palette.text : Palette.secondaryText
        return HStack(spacing: 12) {
            FileSymbol(isFolder: item.kind == .folder)
            Text(model.name(of: item.path)).textStyle(.body)
                .lineLimit(1).truncationMode(.middle).help(model.name(of: item.path))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let size = item.size {
                Text(size.bytesInEnglish()).textStyle(.small)
                    .foregroundStyle(detail).fixedSize()
            }
            Text(item.modified.formatted(date: .abbreviated, time: .omitted)).textStyle(.small)
                .foregroundStyle(detail).lineLimit(1).fixedSize()
                .frame(minWidth: 96, alignment: .trailing)
            if item.kind == .folder {
                Button {
                    Task { await model.open(folder: item.path) }
                } label: {
                    chevron.frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(model.name(of: item.path))")
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 43)
        .listRow(isSelected: isSelected, on: Palette.paper, hasLine: !isLast)
    }

    // MARK: Restoring

    private func page(
        dogHasFile: Bool, @ViewBuilder content: () -> some View
    ) -> some View {
        PanelWindow(
            title: AppWindow.restore.title, heading: LocalizedStringKey(model.work.title),
            dogHasFile: dogHasFile, top: 80,
            content: {
                NameNote("From", source.shownName)
                content()
            }, footer: { EmptyView() })
    }

    private func running(_ progress: RestoreProgress?) -> some View {
        page(dogHasFile: true) {
            if let progress, progress.totalBytes > 0 {
                ProgressBar(
                    done: Double(progress.bytesDone) / Double(progress.totalBytes),
                    label: "Restore progress")
                Text(
                    """
                    \(progress.filesDone.inEnglish) of \(progress.totalFiles.inEnglish) files, \
                    \(progress.bytesDone.bytesInEnglish()) of \
                    \(progress.totalBytes.bytesInEnglish())
                    """
                )
                .textStyle(.body).monospacedDigit()
            } else {
                waiting("Getting ready")
            }
            Button("Stop", action: model.stop).buttonStyle(.secondary)
        }
    }

    @ViewBuilder private func done(_ result: RestoreResult, _ folder: URL) -> some View {
        switch result {
        case .complete:
            page(dogHasFile: true) {
                Text(
                    "Everything you chose is in the folder “\(folder.lastPathComponent)”, inside the same folders as before."
                )
                .textStyle(.body)
                if let doubt = model.doubt { ProblemText(Explanation(doubt)) }
                resultButtons(folder)
            }
        case .incomplete(let missed, _):
            page(dogHasFile: false) {
                if let why = result.explanation {
                    ProblemText(
                        Explanation(model.short(why.words), details: why.details.map(model.short)))
                }
                if !missed.isEmpty { list(of: missed) }
                resultButtons(folder)
            }
        }
    }

    private func list(of missed: [MissedItem]) -> some View {
        ScrollView {
            // Only draws what is visible, because thousands of files can be missing.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(missed, id: \.path) { item in
                    if item.path != missed.first?.path { Line().padding(.horizontal, 16) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.short(item.path)).textStyle(.strong)
                        Text(model.short(item.restoreExplanation)).textStyle(.small)
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
        .frame(height: 220)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func stopped(_ folder: URL?) -> some View {
        page(dogHasFile: false) {
            if let folder {
                Text(
                    "What was restored until then is in the folder “\(folder.lastPathComponent)”. The last files in it may be cut off."
                )
                .textStyle(.body)
                resultButtons(folder)
            } else {
                Text("Nothing was restored, and your backups were not changed.").textStyle(.body)
                backButton
            }
        }
    }

    private func failed(_ reason: Explanation, _ folder: URL?) -> some View {
        page(dogHasFile: false) {
            ProblemText(reason)
            HStack(spacing: 10) {
                if let folder {
                    Button("Show in Finder") { model.showInFinder(folder) }.buttonStyle(.primary)
                }
                backButton
            }
        }
    }

    /// Leads to where the result was opened from.
    private var backButton: some View {
        Button(
            model.versions == nil ? "Back to the Backups" : "Back to the Versions",
            action: model.closeResult
        )
        .buttonStyle(.secondary)
    }

    @ViewBuilder private func resultButtons(_ folder: URL) -> some View {
        if let reminder { Text(reminder).textStyle(.body) }
        HStack(spacing: 10) {
            Button("Show in Finder") { model.showInFinder(folder) }.buttonStyle(.primary)
            backButton
        }
    }
}

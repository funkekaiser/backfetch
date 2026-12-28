import BackfetchCore
import SwiftUI

/// The restore window: backups on the left, what is in one on the right.
struct RestoreView: View {
    @Bindable var model: RestoreModel
    var title = AppWindow.restore.title

    var body: some View {
        Group {
            switch model.work {
            case .none:
                if let versions = model.versions {
                    VersionsView(model: versions, restore: model)
                } else {
                    browser
                }
            case .running(let progress): running(progress)
            case .done(let result, let folder): done(result, folder)
            case .stopped(let folder): stopped(folder)
            case .failed(let reason): failed(reason)
            }
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
        .inWindowFrame(title: title)
        .task { if model.snapshots == nil { await model.load() } }
    }

    // MARK: Looking around

    @ViewBuilder private var browser: some View {
        if let snapshots = model.snapshots, !snapshots.isEmpty {
            VStack(spacing: 0) {
                if let problem = model.listProblem {
                    ProblemText(problem).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
                HStack(spacing: 0) {
                    backups(snapshots).frame(width: 250)
                    Divider()
                    files
                }
            }
        } else {
            VStack(spacing: 14) {
                if let problem = model.problem {
                    ProblemText(problem)
                    Button("Try Again") { Task { await model.load() } }
                } else if model.snapshots == nil {
                    ProgressView()
                    Text("Reading the list of backups")
                } else {
                    Text("There are no backups yet.")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.time.formatted(date: .abbreviated, time: .shortened))
                if snapshot.isComplete {
                    Text("Complete").font(.callout).foregroundStyle(.secondary)
                } else {
                    Label {
                        Text("Incomplete")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.warning)
                    }
                    .font(.callout)
                }
            }
            .padding(.vertical, 3)
            .accessibilityElement(children: .combine)
        }
        .accessibilityLabel("Backups")
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let snapshot = model.snapshot, !snapshot.isComplete {
                ProblemText(
                    "This backup is incomplete. Something you look for may be missing here but be in another one."
                )
                .padding(12)
                Divider()
            }
            trail.padding(12)
            Divider()
            list.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            if model.items != nil, let problem = model.problem {
                ProblemText(problem).padding([.horizontal, .top], 12)
            }
            HStack {
                Text("Files come back into a new folder. Nothing is overwritten.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Show All Versions", action: model.showVersions)
                    .disabled(!model.canShowVersions)
                Button(restoreTitle, action: model.pickPlaceAndRestore)
                    .buttonStyle(.primary).disabled(!model.canRestore)
            }
            .padding(12)
        }
    }

    private var restoreTitle: String {
        switch model.selected.count {
        case 0: "Restore This Folder…"
        case 1: "Restore 1 Item…"
        default: "Restore \(model.selected.count) Items…"
        }
    }

    private var trail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.trail, id: \.self) { folder in
                    if folder == model.folder {
                        Text(model.name(of: folder)).textStyle(.smallTitle)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Button(model.name(of: folder)) { Task { await model.open(folder: folder) } }
                            .buttonStyle(.link).foregroundStyle(Palette.accent)
                        Image(systemName: "chevron.right").font(.caption)
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
            }
        }
        .defaultScrollAnchor(.trailing, for: .initialOffset)
    }

    @ViewBuilder private var list: some View {
        if let items = model.items {
            if items.isEmpty {
                Text("This folder is empty.").foregroundStyle(.secondary)
            } else {
                List(items, id: \.path, selection: $model.selected) { item in row(item) }
                    .contextMenu(forSelectionType: String.self) { _ in
                    } primaryAction: { paths in
                        guard let path = paths.first, paths.count == 1,
                            items.contains(where: { $0.path == path && $0.kind == .folder })
                        else { return }
                        Task { await model.open(folder: path) }
                    }
                    .accessibilityLabel("Files in this backup")
            }
        } else if let problem = model.problem {
            VStack(spacing: 14) {
                ProblemText(problem)
                Button("Try Again") { Task { await model.open(folder: model.folder) } }
            }
            .padding(24)
        } else {
            ProgressView().accessibilityLabel("Reading the folder")
        }
    }

    private func row(_ item: BackedUpItem) -> some View {
        HStack {
            Image(systemName: item.kind == .folder ? "folder.fill" : "doc")
                .foregroundStyle(Palette.accent).frame(width: 20).accessibilityHidden(true)
            Text(model.name(of: item.path)).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let size = item.size {
                Text(size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
            }
            Text(item.modified.formatted(date: .abbreviated, time: .omitted))
                .foregroundStyle(.secondary).frame(width: 100, alignment: .trailing)
            if item.kind == .folder {
                Button {
                    Task { await model.open(folder: item.path) }
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Open \(model.name(of: item.path))")
            } else {
                Image(systemName: "chevron.right").hidden()
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Restoring

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 16, content: content)
            .frame(maxWidth: 480, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func running(_ progress: RestoreProgress?) -> some View {
        page {
            Text("Restoring your files").textStyle(.title).accessibilityAddTraits(.isHeader)
            if let progress, progress.totalBytes > 0 {
                ProgressBar(
                    done: Double(progress.bytesDone) / Double(progress.totalBytes),
                    label: "Restore progress")
                Text(
                    """
                    \(progress.filesDone.formatted()) of \(progress.totalFiles.formatted()) files, \
                    \(progress.bytesDone.formatted(.byteCount(style: .file))) of \
                    \(progress.totalBytes.formatted(.byteCount(style: .file)))
                    """
                )
                .monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear).accessibilityLabel("Restore progress")
                Text("Getting ready")
            }
            Button("Stop", action: model.stop)
        }
    }

    private func done(_ result: RestoreResult, _ folder: URL) -> some View {
        page {
            switch result {
            case .complete:
                Text("Your files are back").textStyle(.title).accessibilityAddTraits(.isHeader)
                Text(
                    "Everything you chose is in the folder “\(folder.lastPathComponent)”, inside the same folders as before."
                )
                .fixedSize(horizontal: false, vertical: true)
                if model.isFromIncompleteBackup {
                    ProblemText(
                        "But this backup is incomplete. If something is missing, look in another one."
                    )
                }
                if model.versions?.version?.mayBeUnusable == true {
                    ProblemText(VersionsView.mayBeUnusable)
                }
            case .incomplete(let missed, let reason):
                Text("Some files are missing").textStyle(.title).accessibilityAddTraits(.isHeader)
                ProblemText("Not everything could be restored. Try the same with another backup.")
                if let reason {
                    Text(model.short(reason)).fixedSize(horizontal: false, vertical: true)
                }
                if !missed.isEmpty {
                    List(missed, id: \.path) { item in
                        VStack(alignment: .leading) {
                            Text(model.short(item.path)).lineLimit(2).truncationMode(.middle)
                            Text(model.short(item.reason)).foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                    }
                    .listStyle(.bordered)
                }
            }
            resultButtons(folder)
        }
    }

    private func stopped(_ folder: URL) -> some View {
        page {
            Text("The restore was stopped").textStyle(.title).accessibilityAddTraits(.isHeader)
            Text(
                "What was restored until then is in the folder “\(folder.lastPathComponent)”. The last files in it may be cut off."
            )
            .fixedSize(horizontal: false, vertical: true)
            resultButtons(folder)
        }
    }

    private func failed(_ reason: String) -> some View {
        page {
            Text("The restore did not work").textStyle(.title).accessibilityAddTraits(.isHeader)
            ProblemText(reason)
            Button(backTitle, action: model.closeResult).controlSize(.large)
        }
    }

    /// Where the result was opened from.
    private var backTitle: String {
        model.versions == nil ? "Back to the Backups" : "Back to the Versions"
    }

    private func resultButtons(_ folder: URL) -> some View {
        HStack {
            Button("Show in Finder") { model.showInFinder(folder) }
                .buttonStyle(.primary)
            Button(backTitle, action: model.closeResult)
        }
        .controlSize(.large)
    }
}

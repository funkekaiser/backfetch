import BackfetchCore
import SwiftUI

/// All versions of one file, to choose the one to restore.
struct VersionsView: View {
    @Bindable var model: VersionsModel
    var restore: RestoreModel

    static let mayBeUnusable =
        "This copy may be unusable, because the file may have been in use during the backup."

    private static let dateWidth = 190.0
    private static let sizeWidth = 90.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("All versions of “\(restore.name(of: model.path))”").font(.heading)
                    .accessibilityAddTraits(.isHeader)
                Text(restore.short(model.path)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if let problem = restore.listProblem { ProblemText(problem) }
                if let unsearchedText { ProblemText(unsearchedText) }
            }
            .padding(12)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button(
                    isSearching ? "Cancel" : "Back to the Backups", action: restore.closeVersions
                )
                .keyboardShortcut(.cancelAction)
                Spacer()
                Text("Versions from before the file was renamed or moved are not in this list.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Restore This Version…", action: restore.pickPlaceAndRestoreVersion)
                    .buttonStyle(.borderedProminent).disabled(model.version == nil)
            }
            .padding(12)
        }
        .task(id: model.attempt) { await model.load() }
    }

    private var isSearching: Bool {
        guard case .running = model.search else { return false }
        return true
    }

    private var unsearchedText: String? {
        guard case .done(let found) = model.search, found.unsearched > 0 else { return nil }
        let backups =
            found.unsearched == 1
            ? "1 backup" : "\(found.unsearched.formatted()) backups"
        return
            "\(backups) could not be searched. Damage can be the reason, or a clean-up that has just removed old backups. There may be more versions."
    }

    @ViewBuilder private var content: some View {
        switch model.search {
        case .running(let progress): running(progress)
        case .failed(let reason):
            VStack(spacing: 14) {
                ProblemText(reason)
                Button("Try Again", action: model.tryAgain)
            }
            .padding(24)
        case .done(let found):
            if found.versions.isEmpty {
                Text("No version of this file was found.").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    header
                    List(
                        found.versions, id: \.snapshot.id, selection: $model.selected,
                        rowContent: row
                    )
                    .accessibilityLabel("Versions, newest first")
                }
            }
        }
    }

    private func running(_ progress: SearchProgress?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let progress, progress.total > 0 {
                ProgressBar(
                    done: Double(progress.done) / Double(progress.total), label: "Search progress")
                Text(
                    progress.isComparing
                        ? "Comparing versions: \(progress.done.formatted()) of \(progress.total.formatted())"
                        : "\(progress.done.formatted()) of \(progress.total.formatted()) backups searched"
                )
                .monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear).accessibilityLabel("Search progress")
                Text("Getting ready")
            }
        }
        .frame(maxWidth: 360)
        .padding(24)
    }

    private var header: some View {
        HStack {
            Text("Backup").frame(width: Self.dateWidth, alignment: .leading)
            Text("File last changed")
            Spacer()
            Text("Size").frame(width: Self.sizeWidth, alignment: .trailing)
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4)
        .accessibilityHidden(true)
    }

    private func row(_ version: FileVersion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(date(version.snapshot.time))
                    .frame(width: Self.dateWidth, alignment: .leading)
                    .accessibilityLabel("Backup of \(date(version.snapshot.time))")
                Text(date(version.file.modified)).foregroundStyle(.secondary)
                    .accessibilityLabel("File last changed \(date(version.file.modified))")
                Spacer()
                Text((version.file.size ?? 0).formatted(.byteCount(style: .file)))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.sizeWidth, alignment: .trailing)
            }
            .monospacedDigit()
            if !version.snapshot.isComplete {
                Label {
                    Text(
                        version.mayBeUnusable
                            ? "Incomplete backup. \(Self.mayBeUnusable)" : "Incomplete backup"
                    )
                    .fixedSize(horizontal: false, vertical: true)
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

    private func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

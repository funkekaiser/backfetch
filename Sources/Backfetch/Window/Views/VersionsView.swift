import BackfetchCore
import SwiftUI

/// All versions of one file, to choose the one to restore.
struct VersionsView: View {
    @Bindable var model: VersionsModel
    var restore: RestoreModel
    /// The name of the place, if there are two.
    var name: String?
    /// See ``RestoreView/place``.
    var place: String?
    var others: [OtherPlace] = []

    static let mayBeUnusable =
        "This copy may be unusable, because the file may have been in use during the backup."

    private static let dateWidth = 200.0
    private static let sizeWidth = 90.0

    var body: some View {
        WindowFrame(title: AppWindow.restore.title) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("All versions of “\(restore.name(of: model.path))”").textStyle(.title)
                        .accessibilityAddTraits(.isHeader)
                    Text(restore.short(model.path)).textStyle(.small)
                        .foregroundStyle(Palette.secondaryText)
                        .textSelection(.enabled)
                    PlaceNote("From", name)
                }
                OtherPlaces(places: others)
                if let problem = restore.listProblem { ProblemText(problem) }
                if let unsearchedText { ProblemText(unsearchedText) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 8, leading: 28, bottom: 14, trailing: 28))
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 20) {
                Button(
                    isSearching ? "Cancel" : "Back to the Backups", action: restore.closeVersions
                )
                .buttonStyle(.secondary).fixedSize().keyboardShortcut(.cancelAction)
                Text("Versions from before the file was renamed or moved are not in this list.")
                    .textStyle(.small).foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Restore This Version…", action: restore.pickPlaceAndRestoreVersion)
                    .buttonStyle(.primary).fixedSize().disabled(model.version == nil)
            }
            .padding(EdgeInsets(top: 12, leading: 28, bottom: 20, trailing: 28))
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
            VStack(alignment: .leading, spacing: 18) {
                ProblemText(reason)
                Button("Try Again", action: model.tryAgain).buttonStyle(.secondary)
            }
            .padding(.horizontal, 28)
        case .done(let found):
            if found.versions.isEmpty {
                Text(restore.noVersionsText(of: model.path, place: place)).textStyle(.body)
                    .foregroundStyle(Palette.secondaryText).padding(.horizontal, 28)
            } else {
                VStack(spacing: 0) {
                    header
                    List(found.versions, id: \.snapshot.id, selection: $model.selected) {
                        row($0, isLast: $0.snapshot.id == found.versions.last?.snapshot.id)
                    }
                    .plainList()
                    .accessibilityLabel("Versions, newest first")
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func running(_ progress: SearchProgress?) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let progress, progress.total > 0 {
                ProgressBar(
                    done: Double(progress.done) / Double(progress.total), label: "Search progress")
                Text(
                    progress.isComparing
                        ? "Comparing versions: \(progress.done.formatted()) of \(progress.total.formatted())"
                        : "\(progress.done.formatted()) of \(progress.total.formatted()) backups searched"
                )
                .textStyle(.body).monospacedDigit()
            } else {
                HStack(spacing: 10) {
                    Spinner().accessibilityLabel("Search progress")
                    Text("Getting ready").textStyle(.body)
                }
            }
        }
        .padding(.horizontal, 28)
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Backup").textStyle(.small).frame(width: Self.dateWidth, alignment: .leading)
                Text("File last changed").textStyle(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Size").textStyle(.small).frame(width: Self.sizeWidth, alignment: .trailing)
            }
            .padding(.bottom, 6)
            Line()
        }
        .foregroundStyle(Palette.secondaryText)
        .padding(.horizontal, 12)
        .accessibilityHidden(true)
    }

    private func row(_ version: FileVersion, isLast: Bool) -> some View {
        let isSelected = version.snapshot.id == model.selected
        let detail = isSelected ? Palette.text : Palette.secondaryText
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Text(date(version.snapshot.time)).textStyle(isSelected ? .strong : .body)
                    .lineLimit(1).frame(width: Self.dateWidth, alignment: .leading)
                    .accessibilityLabel("Backup of \(date(version.snapshot.time))")
                Text(date(version.file.modified)).textStyle(.small).foregroundStyle(detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("File last changed \(date(version.file.modified))")
                Text((version.file.size ?? 0).formatted(.byteCount(style: .file)))
                    .textStyle(.small).foregroundStyle(detail)
                    .frame(width: Self.sizeWidth, alignment: .trailing)
            }
            if !version.snapshot.isComplete {
                HStack(alignment: .top, spacing: 6) {
                    WarningSign(size: 12).foregroundStyle(Palette.warning).frame(height: 20)
                        .accessibilityHidden(true)
                    Text(
                        version.mayBeUnusable
                            ? "Incomplete backup. \(Self.mayBeUnusable)" : "Incomplete backup"
                    )
                    .textStyle(.small)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .listRow(isSelected: isSelected, on: Palette.paper, hasLine: !isLast)
        .accessibilityElement(children: .combine)
    }

    private func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

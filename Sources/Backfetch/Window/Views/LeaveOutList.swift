import SwiftUI

/// The files and folders that are left out, with + and −. In setup and in the settings.
struct LeaveOutList: View {
    var paths: [String]
    /// A path as people know it.
    var short: (String) -> String
    /// Lets the user choose what else to leave out.
    var add: () -> Void
    /// Files and folders that were dropped on the list.
    var drop: ([URL]) -> Void
    /// Backs these up again.
    var include: (Set<String>) -> Void
    /// Whether that is possible here.
    var canInclude: (String) -> Bool = { _ in true }
    @State private var selected: Set<String> = []

    private static let rowHeight = 34.0

    var body: some View {
        LinedGroup {
            list
            buttons
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            drop(files)
            return !files.isEmpty
        }
    }

    @ViewBuilder private var list: some View {
        if paths.isEmpty {
            Text("Nothing is left out. Drop a folder here, or click +.").textStyle(.small)
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, 16).padding(.vertical, 12)
        } else {
            List(paths, id: \.self, selection: $selected) { path in
                HStack(spacing: 10) {
                    FileSymbol(size: 18)
                    Text(short(path)).textStyle(.body)
                        .lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 8)
                .frame(height: Self.rowHeight)
                .listRow(isSelected: selected.contains(path), on: Palette.card)
                .help(short(path))
            }
            .plainList()
            .padding(.horizontal, 8)
            // Of more than eight, half a row shows that the list goes on.
            .frame(height: Self.rowHeight * (paths.count > 8 ? 7.5 : Double(paths.count)))
            .padding(.vertical, 6)
            .accessibilityLabel("Files and folders that are left out")
        }
    }

    /// Whether all that are selected can be backed up again. One can be gone from the list meanwhile.
    private var canIncludeSelected: Bool {
        !selected.isEmpty && selected.allSatisfy { !paths.contains($0) || canInclude($0) }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(action: add) { Image(systemName: "plus") }
                .accessibilityLabel("Leave out a file or folder")
                .help("Leave out a file or folder")
            Button {
                let paths = selected
                selected = []
                include(paths)
            } label: {
                Image(systemName: "minus")
            }
            .disabled(!canIncludeSelected)
            .accessibilityLabel("Back up the selected ones again")
            .help(
                selected.isEmpty || canIncludeSelected
                    ? "Back up the selected ones again"
                    : "This was left out before. You can change it in Settings.")
        }
        .buttonStyle(.round)
        .padding(.horizontal, 16).padding(.vertical, 9)
    }
}

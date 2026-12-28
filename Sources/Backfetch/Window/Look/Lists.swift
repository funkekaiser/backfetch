import SwiftUI

extension View {
    /// A `List` of macOS without its own look. Each of its rows needs ``listRow(isSelected:on:hasLine:)``.
    func plainList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            // The margin that macOS leaves at both sides.
            .padding(.horizontal, -8)
    }

    /// A row of a ``plainList()``, which shows in our colour whether it is selected.
    ///
    /// - Parameters:
    ///   - area: what the list lies on.
    ///   - hasLine: whether there is a line below it.
    func listRow(isSelected: Bool, on area: Palette.Pair, hasLine: Bool = false) -> some View {
        VStack(spacing: 0) {
            frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if isSelected { RoundedRectangle(cornerRadius: 9).fill(Palette.selection) }
                }
            if hasLine { Line().padding(.horizontal, 12) }
        }
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        // Covers the selection of macOS, whose colour cannot be changed.
        .listRowBackground(Rectangle().fill(area))
    }
}

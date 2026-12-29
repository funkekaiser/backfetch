import SwiftUI

/// The yearly question about the recovery sheet, in the menu.
struct SheetQuestionView: View {
    /// How many there are, one for each destination.
    var sheets = 1
    var confirm: () -> Void
    var show: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SheetQuestion.title(sheets: sheets)).textStyle(.smallTitle)
                .accessibilityAddTraits(.isHeader)
            Text(SheetQuestion.text(sheets: sheets)).textStyle(.body)
            HStack(spacing: 8) {
                Button(sheets > 1 ? "I Have Them" : "I Have It", action: confirm)
                Button(sheets > 1 ? "Open Settings…" : "Show It Again…", action: show)
            }
            .buttonStyle(.small)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

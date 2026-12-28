import SwiftUI

/// The yearly question about the recovery sheet, in the menu.
struct SheetQuestionView: View {
    /// Whether there are two places, each with a sheet of its own.
    var hasTwo = false
    var confirm: () -> Void
    var show: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SheetQuestion.title(hasTwo: hasTwo)).textStyle(.smallTitle)
                .accessibilityAddTraits(.isHeader)
            Text(SheetQuestion.text(hasTwo: hasTwo)).textStyle(.body)
            HStack(spacing: 8) {
                Button(hasTwo ? "I Have Them" : "I Have It", action: confirm)
                Button(hasTwo ? "Show Them Again…" : "Show It Again…", action: show)
            }
            .buttonStyle(.small)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

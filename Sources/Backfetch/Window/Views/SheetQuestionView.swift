import SwiftUI

/// The yearly question about the recovery sheet, in the menu.
struct SheetQuestionView: View {
    var confirm: () -> Void
    var show: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SheetQuestion.title).textStyle(.smallTitle).accessibilityAddTraits(.isHeader)
            Text(SheetQuestion.text).textStyle(.body)
            HStack(spacing: 8) {
                Button("I Have It", action: confirm)
                Button("Show It Again…", action: show)
            }
            .buttonStyle(.small)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

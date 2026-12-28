import SwiftUI

/// The yearly question about the recovery sheet, in the menu.
struct SheetQuestionView: View {
    var confirm: () -> Void
    var show: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SheetQuestion.title).font(.smallHeading).accessibilityAddTraits(.isHeader)
            Text(SheetQuestion.text)
            HStack {
                Button("I Have It", action: confirm)
                Button("Show It Again…", action: show)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

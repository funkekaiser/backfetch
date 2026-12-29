import AppKit
import BackfetchCore
import SwiftUI

/// The recovery sheet as it is printed: one page, always light, with text that can be copied from a PDF.
final class SheetPage: NSView {
    private let sheet: RecoverySheet

    init(sheet: RecoverySheet, paper: NSSize) {
        self.sheet = sheet
        super.init(frame: NSRect(origin: .zero, size: paper))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(.white)
        context.fill(bounds)
        // The page is laid out 794 points wide, as A4 is on a screen. If it is too long for the paper, such as with long
        // folder names, it is laid out wider, and all of it gets smaller.
        var width = 794.0
        var isDrawn = false
        while !isDrawn {
            let renderer = ImageRenderer(
                content: PrintedSheet(sheet: sheet).frame(width: width)
                    .environment(\.colorScheme, .light))
            renderer.render { size, draw in
                let scale = bounds.width / size.width
                guard size.height * scale <= bounds.height || width > 3000 else { return }
                context.saveGState()
                context.translateBy(x: 0, y: bounds.height - size.height * scale)
                context.scaleBy(x: scale, y: scale)
                draw(context)
                context.restoreGState()
                isDrawn = true
            }
            width *= 1.05
        }
    }
}

private struct PrintedSheet: View {
    var sheet: RecoverySheet

    private static let margin = 64.0
    private static let heading = TextStyle(
        face: .heading, size: 23, lineHeight: 29, weight: .semibold)
    private static let text = TextStyle(size: 16, lineHeight: 24)
    private static let command = TextStyle(size: 16, lineHeight: 24, weight: .medium)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            keyAndPlace
            VStack(alignment: .leading, spacing: 22) {
                withBackfetch
                Rectangle().fill(Palette.line).frame(height: 1)
                withoutBackfetch
            }
            .padding(.horizontal, Self.margin)
            .padding(.vertical, 22)
        }
        .foregroundStyle(Palette.text, Palette.secondaryText)
        .background(.white)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 32) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppIcon(size: 32)
                    Text("Backfetch").textStyle(Self.heading)
                }
                Text("Recovery sheet").tracking(-0.78)
                    .textStyle(
                        TextStyle(face: .heading, size: 52, lineHeight: 55, weight: .semibold)
                    )
                    .padding(.top, 24)
                Text("Keep this sheet somewhere safe,\nbut not on this Mac.")
                    .textStyle(TextStyle(size: 21, lineHeight: 29))
                    .padding(.top, 12)
            }
            .padding(.bottom, 32)
            Spacer(minLength: 0)
            BigDog(width: 232)
        }
        .padding(.top, 24)
        .padding(.horizontal, Self.margin)
        .foregroundStyle(Palette.onPanel)
        .background(Palette.panel)
    }

    private var keyAndPlace: some View {
        VStack(alignment: .leading, spacing: 20) {
            part("Recovery key") {
                Text(sheet.key.text)
                    .font(TextStyle(size: 27, lineHeight: 36, weight: .semibold).font)
                    // Never on two lines. A key with many wide letters gets a little smaller.
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .background(.white, in: Capsule())
                    .padding(.horizontal, -22)
                explanation(
                    "Without the recovery key nobody can restore the backup.\nAnyone who has the key and can reach the backup can read it."
                )
            }
            part("Backup location") {
                if sheet.place.count == 1 {
                    value(sheet.place[0].value)
                } else {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16) {
                        ForEach(sheet.place, id: \.name) { field in
                            GridRow {
                                explanation(field.name)
                                value(field.value)
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 24)
        .padding(.horizontal, Self.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.printedCard)
    }

    private var withBackfetch: some View {
        part("How to restore with Backfetch") {
            VStack(alignment: .leading, spacing: 0) {
                explanation(sheet.alsoNeeded)
                Text(
                    "Open Backfetch on a new Mac. On the first page of its setup, choose \(Text("“Restore from an Existing Backup”").font(TextStyle(size: 16, lineHeight: 24, weight: .semibold).font).foregroundStyle(Palette.text))."
                )
                .textStyle(Self.text).foregroundStyle(.secondary)
            }
        }
    }

    private var withoutBackfetch: some View {
        part("Optional: How to restore without Backfetch") {
            VStack(alignment: .leading, spacing: 14) {
                Text(
                    "Install restic (\(Text(verbatim: "https://restic.net").underline().foregroundStyle(Palette.accent))), open Terminal and enter these commands. restic asks for the password: that is the recovery key, including the dashes."
                )
                .textStyle(Self.text).foregroundStyle(.secondary)
                ForEach(sheet.steps, id: \.text) { step in
                    VStack(alignment: .leading, spacing: 4) {
                        explanation(step.text)
                        ForEach(step.commands, id: \.self) { Text($0).textStyle(Self.command) }
                    }
                }
                explanation(
                    "If this ends with errors, a part of the stored data may be damaged. Try an older backup."
                )
            }
        }
    }

    private func part(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).textStyle(Self.heading)
            content()
        }
    }

    private func explanation(_ text: String) -> some View {
        Text(text).textStyle(Self.text).foregroundStyle(.secondary)
    }

    private func value(_ text: String) -> some View {
        Text(text).textStyle(TextStyle(size: 18, lineHeight: 27, weight: .semibold))
    }
}

import AppKit
import SwiftUI

/// The colours of Backfetch, for light and dark mode.
enum Palette {
    static let plum = dynamic(light: 0x5B548F, dark: 0x746BB0)
    /// For text and symbols, which need more contrast than areas.
    static let plumText = dynamic(light: 0x544B93, dark: 0xC0B8F0)
    static let band = dynamic(light: 0xE5E3F2, dark: 0x343149)
    static let warning = dynamic(light: 0xA8324F, dark: 0xF2B0C0)

    // Only for the app icon, which looks the same in both modes.
    static let iconBackground = Color(nsColor: color(0x5B548F))
    static let fur = Color(nsColor: color(0xEDECF6))
    static let ear = Color(nsColor: color(0xBCB7DE))
    static let file = Color(nsColor: color(0xF2B0C0))
    static let paper = Color(nsColor: color(0xFCFBFE))
    static let ink = Color(nsColor: color(0x232036))

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
            })
    }

    private static func color(_ hex: Int) -> NSColor {
        NSColor(
            srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Font {
    /// The headings are round, like the dog.
    static let heading = Font.system(.title2, design: .rounded, weight: .semibold)
    static let smallHeading = Font.system(.headline, design: .rounded, weight: .semibold)
}

extension View {
    /// The button that the Return key presses, in our colour.
    func isDefaultButton() -> some View {
        buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    }
}

/// Says that something went wrong. With a symbol, so that it does not depend on the colour.
struct ProblemText: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(Palette.warning)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Problem: \(text)")
    }
}

/// How much is done, in our colour. macOS gives its own bar the colour of the system in some cases.
struct ProgressBar: View {
    /// From 0 to 1.
    var done: Double
    var label: LocalizedStringKey

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Palette.plumText).frame(
                    width: space.size.width * min(1, max(0, done)))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(done.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// A sentence with a symbol in front of it.
struct Point: View {
    var symbol: String
    var text: LocalizedStringKey

    init(_ symbol: String, _ text: LocalizedStringKey) {
        self.symbol = symbol
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Palette.plumText).frame(width: 20)
                .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The dog as in the menu bar, larger.
struct DogPicture: View {
    var pose: DogPose
    var width: Double
    var color = Palette.plumText

    var body: some View {
        Canvas { context, size in
            let color = color.resolve(in: context.environment).cgColor
            // Drawn anew for every size, because an enlarged small picture would be blurred.
            context.withCGContext { cgContext in
                let scale = size.width / DogPose.size.width
                cgContext.scaleBy(x: scale, y: scale)
                pose.draw(in: cgContext, color: color)
            }
        }
        .frame(width: width, height: width * DogPose.size.height / DogPose.size.width)
        .accessibilityHidden(true)
    }
}

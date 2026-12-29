import AppKit
import SwiftUI

/// The colours of Backfetch, for light and dark mode.
enum Palette {
    // MARK: Areas

    /// Behind everything.
    static let paper = Pair(0xFCFBFE, 0x1A1924)
    /// Behind a group of lines.
    static let card = Pair(0xF1F0F8, 0x272536)
    /// Behind buttons that are not the main one, and the empty part of a bar.
    static let control = Pair(0xE3E1EF, 0x3B3850)
    /// The chosen one of several segments.
    static let chosen = Pair(0xFCFBFE, 0x4C4867)
    /// The selected line of a list.
    static let selection = Pair(0xD8D5EA, 0x434059)
    /// The top of the menu and the side of a window. Text on it is ``onPanel``.
    static let panel = Pair(0x5B548F, 0x37325C)
    static let onPanel = Pair(0xFFFFFF, 0xFFFFFF)
    /// Behind the recovery key on the printed sheet, which is always light.
    static let printedCard = Pair(0xE5E3F2, 0xE5E3F2)
    /// The main button, links and symbols. Text on it is ``onAccent``.
    static let accent = Pair(0x544B93, 0xC0B8F0)
    static let onAccent = Pair(0xFFFFFF, 0x1A1924)

    // MARK: Text and lines

    static let text = Pair(0x232036, 0xEDECF6)
    static let secondaryText = Pair(0x575670, 0xB5B3C8)
    static let warning = Pair(0xA8324F, 0xF2B0C0)
    static let line = Pair(0xCDCAE0, 0x434059)
    /// Around a text field, and symbols that matter less.
    static let border = Pair(0x7C78A0, 0x8F8BAE)

    // MARK: The dog, which looks the same in both modes

    static let iconBackground = Pair(0x5B548F, 0x5B548F)
    static let fur = Pair(0xEDECF6, 0xEDECF6)
    static let furShade = Pair(0xD3CFE8, 0xD3CFE8)
    static let ear = Pair(0xBCB7DE, 0xBCB7DE)
    static let file = Pair(0xF2B0C0, 0xF2B0C0)
    static let foldedCorner = Pair(0xFCFBFE, 0xFCFBFE)
    static let lock = Pair(0x5C1F33, 0x5C1F33)
    static let ink = Pair(0x232036, 0x232036)

    /// One colour for light mode and one for dark mode.
    struct Pair: ShapeStyle {
        var light: Int
        var dark: Int

        init(_ light: Int, _ dark: Int) {
            self.light = light
            self.dark = dark
        }

        func resolve(in environment: EnvironmentValues) -> Color.Resolved {
            let hex = environment.colorScheme == .dark ? dark : light
            return Color.Resolved(
                red: Float(hex >> 16 & 0xFF) / 255, green: Float(hex >> 8 & 0xFF) / 255,
                blue: Float(hex & 0xFF) / 255)
        }

        /// For what takes only a `Color`, such as `tint`.
        var color: Color { Color(nsColor: nsColor) }

        var nsColor: NSColor {
            NSColor(name: nil) { [self] appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                let hex = isDark ? dark : light
                return NSColor(
                    srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                    blue: Double(hex & 0xFF) / 255, alpha: 1)
            }
        }
    }
}

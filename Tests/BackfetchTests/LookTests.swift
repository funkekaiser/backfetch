import CoreText
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct LookTests {
    @Test(arguments: AppFont.allCases)
    func theFontsComeWithTheApp(font: AppFont) throws {
        let descriptor = try #require(font.descriptor)
        let name = try #require(
            CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String)
        #expect(name == (font == .fredoka ? "Fredoka" : "Atkinson Hyperlegible Next"))
    }

    @Test func aMissingOrBrokenFontIsNotUsed() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-fonts-\(UUID().uuidString)")
        #expect(AppFont.read(from: nil).isEmpty)
        #expect(AppFont.read(from: folder).isEmpty)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("no font".utf8).write(to: folder.appending(path: AppFont.atkinson.fileName))
        #expect(AppFont.read(from: folder).isEmpty)
    }

    /// Without the right axis, all weights would look the same.
    @Test func weightsDiffer() throws {
        func width(_ style: TextStyle) throws -> Double {
            let font = try #require(style.ctFont)
            let text = NSAttributedString(
                string: "Backfetch",
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
        }
        #expect(try width(.body) < width(.strong))
        #expect(try width(.small) < width(.smallMedium))
    }

    @Test func allTextIsEasyToRead() {
        let pairs: [(text: Palette.Pair, areas: [Palette.Pair])] = [
            (
                Palette.text,
                [Palette.paper, Palette.card, Palette.control, Palette.chosen, Palette.selection]
            ),
            (Palette.secondaryText, [Palette.paper, Palette.card, Palette.control]),
            (Palette.warning, [Palette.paper, Palette.card]),
            (Palette.accent, [Palette.paper, Palette.card]),
            (Palette.onAccent, [Palette.accent]), (Palette.onPanel, [Palette.panel]),
        ]
        for (text, areas) in pairs {
            for area in areas {
                #expect(contrast(text.light, area.light) >= 4.5, "\(text) on \(area), light")
                #expect(contrast(text.dark, area.dark) >= 4.5, "\(text) on \(area), dark")
            }
        }
    }

    /// As the accessibility guidelines for the web (WCAG) define it.
    private func contrast(_ one: Int, _ other: Int) -> Double {
        func brightness(_ hex: Int) -> Double {
            let parts = [hex >> 16 & 0xFF, hex >> 8 & 0xFF, hex & 0xFF].map { part in
                let value = Double(part) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        let (a, b) = (brightness(one), brightness(other))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

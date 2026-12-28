import CoreText
import Foundation
import SwiftUI

/// The fonts that come with the app. Without them, the fonts of macOS are used.
enum AppFont: CaseIterable {
    /// For headings.
    case fredoka
    /// For all other text.
    case atkinson

    /// The name of the file in `packaging/fonts`.
    var fileName: String {
        switch self {
        case .fredoka: "Fredoka.ttf"
        case .atkinson: "AtkinsonHyperlegibleNext.ttf"
        }
    }

    /// Read once, when the first text is drawn. Nil if the file is missing or no font.
    @MainActor var descriptor: CTFontDescriptor? { Self.descriptors[self] }

    @MainActor private static let descriptors = read(from: folder)

    /// Both fonts are read from their files and not installed, so no name can be taken for that of another font.
    static func read(from folder: URL?) -> [AppFont: CTFontDescriptor] {
        var found: [AppFont: CTFontDescriptor] = [:]
        for font in allCases {
            guard let file = folder?.appending(path: font.fileName) else { continue }
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL)
            found[font] = (descriptors as? [CTFontDescriptor])?.first
        }
        return found
    }

    private static var folder: URL? {
        #if DEBUG
            // Development builds and tests are no app bundle.
            URL(filePath: #filePath).appending(path: "../../../../../packaging/fonts").standardized
        #else
            Bundle.main.resourceURL?.appending(path: "Fonts")
        #endif
    }
}

/// The size, weight and line height of a text.
struct TextStyle: Equatable {
    enum Face: Equatable {
        case heading, text, code
    }

    var face = Face.text
    var size: Double
    var lineHeight: Double
    var weight = Font.Weight.regular

    /// The large heading at the side of a window.
    static let panelTitle = heading(27, 32)
    /// The heading of a window or a question.
    static let title = heading(24, 30)
    /// The heading of the menu.
    static let menuTitle = heading(20, 25)
    /// Above a group of settings.
    static let sectionTitle = heading(18, 23)
    /// Above a few lines.
    static let smallTitle = heading(16, 21)

    static let body = TextStyle(size: 15, lineHeight: 21)
    static let strong = TextStyle(size: 15, lineHeight: 21, weight: .semibold)
    /// Explanations below something else.
    static let small = TextStyle(size: 14, lineHeight: 20)
    static let smallMedium = TextStyle(size: 14, lineHeight: 20, weight: .medium)

    /// Keys, paths and commands.
    static func code(_ size: Double, lineHeight: Double) -> TextStyle {
        TextStyle(face: .code, size: size, lineHeight: lineHeight)
    }

    private static func heading(_ size: Double, _ lineHeight: Double) -> TextStyle {
        TextStyle(face: .heading, size: size, lineHeight: lineHeight, weight: .semibold)
    }

    @MainActor var font: Font {
        switch face {
        case .code: .system(size: size, weight: weight, design: .monospaced)
        case .heading, .text:
            ctFont.map { Font($0) }
                ?? .system(
                    size: size, weight: weight, design: face == .heading ? .rounded : .default)
        }
    }

    /// Nil if the font of macOS is used.
    @MainActor var ctFont: CTFont? {
        let font: AppFont? =
            switch face {
            case .heading: .fredoka
            case .text: .atkinson
            case .code: nil
            }
        guard let descriptor = font?.descriptor else { return nil }
        // Each file has all weights in one. This is the axis "wght".
        let weightAxis = 0x7767_6874
        let chosen = CTFontDescriptorCreateCopyWithAttributes(
            descriptor,
            [kCTFontVariationAttribute: [weightAxis: axisValue]] as CFDictionary)
        return CTFontCreateWithFontDescriptor(chosen, size, nil)
    }

    private var axisValue: Double {
        switch weight {
        case .medium: 500
        case .semibold: 600
        default: 400
        }
    }

    /// The space that is missing between two lines.
    @MainActor var leading: Double {
        let font = ctFont ?? CTFontCreateUIFontForLanguage(.system, size, nil)
        guard let font else { return 0 }
        // Text is set with whole points above and below its baseline.
        let height =
            CTFontGetAscent(font).rounded() + CTFontGetDescent(font).rounded()
            + CTFontGetLeading(font)
        return max(0, lineHeight - height)
    }
}

extension View {
    /// Gives a text its look. It takes as many lines as it needs, unless it has a `lineLimit`.
    func textStyle(_ style: TextStyle) -> some View {
        font(style.font)
            .lineSpacing(style.leading)
            // Half of it above and half below, so that one line is as high as each of several.
            .padding(.vertical, style.leading / 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What is outside every window and sheet: colours, the font and the paper behind it.
    func onPaper() -> some View {
        font(TextStyle.body.font)
            .foregroundStyle(Palette.text, Palette.secondaryText)
            .tint(Palette.accent.color)
            .background(Palette.paper, ignoresSafeAreaEdges: .all)
    }

    /// The content of a sheet, or of any window without a title bar.
    func dialog(width: Double) -> some View {
        padding(28).frame(width: width, alignment: .leading).onPaper()
    }
}

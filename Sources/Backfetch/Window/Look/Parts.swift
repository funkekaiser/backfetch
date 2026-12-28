import SwiftUI

/// A thin line between two things.
struct Line: View {
    var body: some View { Rectangle().fill(Palette.line).frame(height: 1) }
}

/// What belongs together, on a darker area, with a line between each two views.
struct LinedGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Lined(inset: 16) { content }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A line of a ``LinedGroup``: something with an explanation, and what can be done with it.
struct GroupLine<Control: View>: View {
    var title: String
    var detail: String?
    /// Lower, where a window has much to show.
    var isDense: Bool
    @ViewBuilder var control: Control

    init(
        _ title: String, detail: String? = nil, isDense: Bool = false,
        @ViewBuilder control: () -> Control = { EmptyView() }
    ) {
        self.title = title
        self.detail = detail
        self.isDense = isDense
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            LineText(title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
            control.layoutPriority(1)
        }
        .padding(.horizontal, 16).padding(.vertical, isDense ? 6 : detail == nil ? 8 : 10)
        .frame(minHeight: isDense ? 36 : 44)
        // Or a parent could make several lines as low as one.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The text of a ``GroupLine``, also for the label of a `Toggle`.
struct LineText: View {
    var title: String
    var detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).textStyle(.body)
            if let detail {
                Text(detail).textStyle(.small).foregroundStyle(Palette.secondaryText)
            }
        }
    }
}

/// Remarks, one below the other, with lines between them.
struct Notes: View {
    var texts: [LocalizedStringKey]

    init(_ texts: LocalizedStringKey...) { self.texts = texts }
    init(_ texts: [LocalizedStringKey]) { self.texts = texts }

    var body: some View {
        Lined(inset: 0) {
            ForEach(texts.indices, id: \.self) { index in
                Text(texts[index]).textStyle(.body).foregroundStyle(Palette.secondaryText)
                    .padding(.vertical, 9)
            }
        }
    }
}

/// Views below each other, with a line between each two.
private struct Lined<Content: View>: View {
    var inset: Double
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(subviews) { subview in
                    if subview.id != subviews.first?.id { Line().padding(.horizontal, inset) }
                    subview
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The sign that something is wrong.
struct WarningSign: View {
    var size = 15.0

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: size))
    }
}

/// Says that something went wrong. With a symbol, so that it does not depend on the colour.
struct ProblemText: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            WarningSign().frame(width: 17, height: 21)
            Text(text).textStyle(.body).textSelection(.enabled)
        }
        .foregroundStyle(Palette.warning)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Problem: \(text)")
    }
}

/// How much is done. macOS gives its own bar the colour of the system in some cases.
struct ProgressBar: View {
    /// From 0 to 1.
    var done: Double
    var label: LocalizedStringKey
    /// On the ``Palette/panel`` it is white.
    var isOnPanel = false

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                if isOnPanel {
                    Capsule().fill(Palette.onPanel.opacity(0.25))
                } else {
                    Capsule().fill(Palette.control)
                }
                Capsule().fill(isOnPanel ? Palette.onPanel : Palette.accent)
                    .frame(width: space.size.width * min(1, max(0, done)))
            }
        }
        .frame(height: 8)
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
            Image(systemName: symbol).foregroundStyle(Palette.accent).frame(width: 20)
                .accessibilityHidden(true)
            Text(text).textStyle(.body)
        }
    }
}

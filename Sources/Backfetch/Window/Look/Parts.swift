import BackfetchCore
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
            .background(Palette.card)
            // The rows of a list have a background too, which would show in the corners.
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// A line of a ``LinedGroup``: something with an explanation, and what can be done with it.
struct GroupLine<Control: View>: View {
    var title: String
    var detail: String?
    /// What is chosen now, in front of the control. It can take several lines.
    var value: String?
    /// Lower, where a window has much to show.
    var isDense: Bool
    @ViewBuilder var control: Control

    init(
        _ title: String, detail: String? = nil, value: String? = nil, isDense: Bool = false,
        @ViewBuilder control: () -> Control = { EmptyView() }
    ) {
        self.title = title
        self.detail = detail
        self.value = value
        self.isDense = isDense
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let value {
                Text(title).textStyle(.body).layoutPriority(1)
                Text(value).textStyle(.small).foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.trailing).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                LineText(title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
            }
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
    var color: Palette.Pair

    init(_ texts: LocalizedStringKey..., color: Palette.Pair = Palette.secondaryText) {
        self.init(texts, color: color)
    }

    init(_ texts: [LocalizedStringKey], color: Palette.Pair = Palette.secondaryText) {
        self.texts = texts
        self.color = color
    }

    var body: some View {
        Lined(inset: 0) {
            ForEach(texts.indices, id: \.self) { index in
                Text(texts[index]).textStyle(.body).foregroundStyle(color)
                    .padding(.vertical, 9)
            }
        }
    }
}

/// Views below each other, with a line between each two.
struct Lined<Content: View>: View {
    var inset = 0.0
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

/// In front of the name of a folder or file.
struct FileSymbol: View {
    var isFolder = true
    var size = 20.0

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: size / 16, y: size / 16)
            if isFolder {
                context.fill(Self.folder, Palette.accent)
            } else {
                context.fill(Self.file, Palette.border)
                context.stroke(Self.lines, Palette.paper, width: 1.2)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // In a square of 16 x 16.
    private static let folder =
        "M1.5 4.2Q1.5 2.5 3.2 2.5L5.7 2.5Q6.4 2.5 6.9 3L7.9 4L12.8 4Q14.5 4 14.5 5.7L14.5 11.8Q14.5 13.5 12.8 13.5L3.2 13.5Q1.5 13.5 1.5 11.8Z"
    private static let file =
        "M4.7 1.5L9 1.5L13 5.5L13 12.8Q13 14.5 11.3 14.5L4.7 14.5Q3 14.5 3 12.8L3 3.2Q3 1.5 4.7 1.5Z"
    private static let lines = "M5.5 8.5L10.5 8.5M5.5 11L9 11"
}

/// In front of a backup disk.
struct DiskSymbol: View {
    private static let size = 22.0

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: Self.size / 16, y: Self.size / 16)
            context.fill(Self.disk, Palette.accent)
            context.stroke(Self.front, Palette.card, width: 1.3)
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }

    // In a square of 16 x 16.
    private static let disk =
        "M4.5 3L11.5 3Q12.5 3 12.9 4L15 9L15 12Q15 13.5 13.5 13.5L2.5 13.5Q1 13.5 1 12L1 9L3.1 4Q3.5 3 4.5 3Z"
    private static let front = "M3.5 10.8L8.5 10.8M12.2 10.8L12.2 10.81"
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
    var problem: Explanation
    /// Whether everything after the first paragraph is only shown after a click, for the menu.
    var isBrief = false

    init(_ problem: Explanation, isBrief: Bool = false) {
        self.problem = problem
        self.isBrief = isBrief
    }

    init(_ text: String) { problem = Explanation(text) }

    var body: some View {
        let words = isBrief ? problem.brief : problem.words
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                WarningSign().frame(width: 17, height: 21)
                Text(words).textStyle(.body).textSelection(.enabled)
            }
            .foregroundStyle(Palette.warning)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Problem: \(words)")
            if let details = isBrief ? problem.more : problem.details {
                HiddenDetails(details).padding(.leading, 27)
            }
        }
    }
}

/// Details that are shown after a click.
struct HiddenDetails: View {
    var details: String
    /// Nil until the user clicks.
    @State private var showsDetails: Bool?
    @Environment(\.showsProblemDetails) private var showsAtOnce

    init(_ details: String) { self.details = details }

    private var isOpen: Bool { showsDetails ?? showsAtOnce }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(isOpen ? "Hide Details" : "Show Details") { showsDetails = !isOpen }
                .buttonStyle(.textLink)
            if isOpen {
                Text(details).textStyle(.small).textSelection(.enabled)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        // Another problem in the same place begins closed.
        .onChange(of: details) { showsDetails = nil }
    }
}

extension EnvironmentValues {
    /// Whether ``HiddenDetails`` are shown at once. Only for pictures.
    @Entry var showsProblemDetails = false
}

/// Something takes a moment, and nobody knows how long. Needs an `accessibilityLabel`.
struct Spinner: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // macOS keeps the colour with which it began, which cannot be seen after a change to the other mode.
        ProgressView().controlSize(.small).id(colorScheme)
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

/// A page over a window: a title, and below it whatever the page is about.
struct Dialog<Content: View>: View {
    var title: String
    var destination: String?
    @ViewBuilder var content: Content

    /// - Parameter destination: the name of the backup destination that it is about, if there are several.
    init(_ title: String, for destination: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.destination = destination
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).textStyle(.title).accessibilityAddTraits(.isHeader)
                NameNote("For", destination)
            }
            content
        }
        .padding(28).frame(width: 540, alignment: .leading).onPaper()
    }
}

/// Says which of several backup destinations something is about. Nothing without a name.
struct NameNote: View {
    var word: String
    var name: String?

    /// - Parameter word: such as "From".
    init(_ word: String, _ name: String?) {
        self.word = word
        self.name = name
    }

    var body: some View {
        if let name {
            Text("\(word) “\(name)”").textStyle(.small).lineLimit(2)
                .foregroundStyle(Palette.secondaryText)
        }
    }
}

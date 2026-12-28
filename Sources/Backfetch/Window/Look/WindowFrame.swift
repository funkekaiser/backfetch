import AppKit
import SwiftUI

extension NSWindow {
    /// A window without a visible title bar. ``WindowFrame`` or ``PanelWindow`` must be around its content.
    convenience init(title: String, content: some View) {
        let controller = NSHostingController(rootView: content)
        // The content begins at the very top, below the three buttons.
        controller.safeAreaRegions = []
        self.init(contentViewController: controller)
        // Otherwise a window that can scroll opens in its smallest size.
        setContentSize(controller.view.intrinsicContentSize)
        // Not visible, but in Mission Control and for VoiceOver.
        self.title = title
        styleMask.insert(.fullSizeContentView)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        // An empty one moves the three buttons to where the design has them.
        toolbar = NSToolbar()
        toolbarStyle = .unified
        backgroundColor = Palette.paper.nsColor
    }
}

/// The measurements of the row with the three buttons.
private enum TitleRow {
    static let height = 52.0
    /// Where a title beside the buttons begins.
    static let afterButtons = 86.0
}

/// A window with its title in the middle.
struct WindowFrame<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Text(title).textStyle(.strong).lineLimit(1)
                .padding(.horizontal, TitleRow.afterButtons)
                .frame(maxWidth: .infinity, minHeight: TitleRow.height)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                // It is the name of the window already.
                .accessibilityHidden(true)
            content
        }
        .onPaper()
    }
}

extension View {
    func inWindowFrame(title: String) -> some View { WindowFrame(title: title) { self } }
}

/// A window with a large title and the dog at the side.
struct PanelWindow<Content: View, Footer: View>: View {
    var title: String
    var heading: LocalizedStringKey
    /// Below the heading.
    var note: LocalizedStringKey?
    /// The number of this step, from 1, and of all steps.
    var step: (number: Int, count: Int)?
    var dogHasFile = true
    /// Above the content: 80 if it should begin beside the heading.
    var top = 32.0
    @ViewBuilder var content: Content
    /// Buttons. Without any, `EmptyView()`.
    @ViewBuilder var footer: Footer

    var body: some View {
        HStack(spacing: 0) {
            panel
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(EdgeInsets(top: top, leading: 32, bottom: 0, trailing: 32))
                }
                // Not a padding, so that something that is scrolled to does not touch the buttons.
                .contentMargins(.bottom, 20, for: .scrollContent)
                .scrollBounceBehavior(.basedOnSize)
                if Footer.self != EmptyView.self {
                    HStack(spacing: 10) { footer }
                        .frame(maxWidth: .infinity)
                        .padding(EdgeInsets(top: 0, leading: 32, bottom: 24, trailing: 32))
                }
            }
        }
        .onPaper()
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).textStyle(.smallMedium).lineLimit(1)
                .padding(.leading, TitleRow.afterButtons)
                .frame(maxWidth: .infinity, minHeight: TitleRow.height, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                Balanced { Text(heading).textStyle(.panelTitle) }
                    .accessibilityAddTraits(.isHeader)
                if let note { Text(note).textStyle(.body) }
                if let step { steps(step.number, of: step.count) }
            }
            .padding(EdgeInsets(top: 24, leading: 24, bottom: 0, trailing: 24))
            Spacer(minLength: 16)
            BigDog(hasFile: dogHasFile).frame(maxWidth: .infinity)
            Rectangle().fill(Color(red: 0.741, green: 0.725, blue: 0.847).opacity(0.45))
                .frame(height: 3).padding(.bottom, 40)
        }
        .frame(width: 280)
        .foregroundStyle(Palette.onPanel)
        .background(Palette.panel)
    }

    @ViewBuilder private func steps(_ number: Int, of count: Int) -> some View {
        Text("Step \(number) of \(count)").textStyle(.body)
        HStack(spacing: 6) {
            ForEach(1...max(1, count), id: \.self) { step in
                Capsule().fill(Palette.onPanel).opacity(step <= number ? 1 : 0.3)
                    .frame(width: 24, height: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A window with a list in an area of its own at the side.
struct SideListWindow<Side: View, Content: View>: View {
    var title: String
    @ViewBuilder var side: Side
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Text(title).textStyle(.strong).lineLimit(1)
                    .padding(.leading, TitleRow.afterButtons - Self.margin)
                    // At the height of the three buttons.
                    .frame(height: TitleRow.height - 2 * Self.margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .accessibilityHidden(true)
                side
            }
            .frame(width: 256)
            // Also if there is no list.
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding([.vertical, .leading], Self.margin)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onPaper()
    }

    private static var margin: Double { 8 }
}

/// Breaks a heading into lines of about the same length.
struct Balanced: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let size = text.sizeThatFits(proposal)
        guard let limit = proposal.width, limit.isFinite, limit > 0 else { return size }
        return text.sizeThatFits(.init(width: width(for: text, limit: limit), height: nil))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        guard let text = subviews.first else { return }
        let width = width(for: text, limit: proposal.width ?? bounds.width)
        text.place(at: bounds.origin, proposal: .init(width: width, height: nil))
    }

    /// The smallest width with which it does not become higher.
    private func width(for text: LayoutSubview, limit: Double) -> Double {
        let height = text.sizeThatFits(.init(width: limit, height: nil)).height
        // As wide as the longest word, or one gets cut in two.
        var (low, high) = (limit / 2, limit)
        while high - low > 1 {
            let middle = (low + high) / 2
            let fits = text.sizeThatFits(.init(width: middle, height: nil)).height <= height
            if fits { high = middle } else { low = middle }
        }
        return high
    }
}

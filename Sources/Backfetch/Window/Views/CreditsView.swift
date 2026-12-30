import BackfetchCore
import SwiftUI

/// Thanks the projects that Backfetch is made with, and shows all licences.
struct CreditsView: View {
    var credits = Result { try Credits.load() }
    /// The file whose text is shown instead of the list.
    @State var shown: String?
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch credits {
            case .success(let credits):
                if let shown {
                    licence(shown, of: credits)
                } else {
                    ScrollView { list(credits) }.scrollBounceBehavior(.basedOnSize)
                }
            case .failure(let error):
                ProblemText(Explanation(error)).padding(28)
                Spacer()
            }
            HStack {
                if shown != nil { Button("Back") { shown = nil }.buttonStyle(.secondary) }
                Spacer()
                Button("Done", action: close).isDefaultButton()
            }
            .padding(EdgeInsets(top: 18, leading: 28, bottom: 28, trailing: 28))
        }
        // The button must be on the screen, however small that is.
        .frame(width: 640, height: min(790, (NSScreen.main?.visibleFrame.height ?? 800) - 40))
        .onPaper()
    }

    // MARK: The list

    private func list(_ credits: Credits) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Credits and Licences").textStyle(.title).accessibilityAddTraits(.isHeader)
            if let restic = credits.others.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "Backfetch is built on \(restic.name), a separate program that stores and encrypts your backups. Many thanks to everybody who works on it, and on everything else in this list."
                    )
                    .textStyle(.body)
                    link(to: restic.link)
                }
            }
            LinedGroup {
                ForEach(credits.others, id: \.file) { credit in
                    line(credit.name, detail: credit.detail, file: credit.file)
                }
            }
            Text("Backfetch").textStyle(.sectionTitle).accessibilityAddTraits(.isHeader)
                .padding(.top, 6)
            Text(Credits.notice).textStyle(.body).textSelection(.enabled)
            LinedGroup {
                line("GNU General Public License", file: Credits.ownLicence)
                if let page = AppVersion.source() {
                    GroupLine("Source code of this version") {
                        Link("Open Page", destination: page).buttonStyle(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 28, leading: 28, bottom: 0, trailing: 28))
    }

    private func line(_ name: String, detail: String? = nil, file: String) -> some View {
        GroupLine(name, detail: detail) {
            Button("Show Licence") { shown = file }.buttonStyle(.small)
                .accessibilityLabel("Show licence: \(name)")
        }
    }

    private func link(to page: URL) -> some View {
        Link(page.absoluteString, destination: page).buttonStyle(.textLink)
    }

    // MARK: One licence

    @ViewBuilder private func licence(_ file: String, of credits: Credits) -> some View {
        let credit = credits.others.first { $0.file == file }
        VStack(alignment: .leading, spacing: 6) {
            Text(credit?.name ?? "Backfetch").textStyle(.title).accessibilityAddTraits(.isHeader)
            if let page = credit?.link ?? AppVersion.source() { link(to: page) }
        }
        .padding(EdgeInsets(top: 28, leading: 28, bottom: 14, trailing: 28))
        switch Result(catching: { try credits.text(of: file) }) {
        case .success(let text):
            LongText(text: text).background(Palette.card)
                .clipShape(RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 28)
        case .failure(let error):
            ProblemText(Explanation(error)).padding(.horizontal, 28)
            Spacer()
        }
    }
}

/// A text of any length. A `Text` would lay out all of it at once, and this only what is visible.
private struct LongText: NSViewRepresentable {
    var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        guard let view = scrollView.documentView as? NSTextView else { return scrollView }
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 10, height: 12)
        // Most licences have lines of up to 80 letters, which fit.
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = Palette.text.nsColor
        view.string = text
        return scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}

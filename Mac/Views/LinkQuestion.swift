import CereaCore
import SwiftUI

/// "Open external link?": the whole address, before anything opens. For links in content that was
/// made (a page of an artifact, a PDF, a preview); links written in a reply open at once, as in the
/// web interface.
///
/// To use it: keep `@State private var link: ExternalLink?`, add
/// `.modifier(LinkQuestion(link: $link, open: store.actions.openLink))`, and on a click call
/// `$link.ask(url)` (for a PDF, `$link.ask(url, mail: true)`). An address that must not be offered
/// shows nothing.
struct LinkQuestion: ViewModifier {
    @Binding var link: ExternalLink?
    let open: (URL) -> Void

    func body(content: Content) -> some View {
        content.sheet(item: $link) { asked in
            LinkQuestionSheet(link: asked, open: { open(asked.url); link = nil }, cancel: { link = nil })
        }
    }
}

extension Binding where Value == ExternalLink? {
    /// One question at a time, however often a page is clicked.
    @MainActor func ask(_ url: URL, mail: Bool = false) {
        guard wrappedValue == nil else { return }
        wrappedValue = ExternalLink(url: url, allowsMail: mail)
    }
}

struct LinkQuestionSheet: View {
    let link: ExternalLink
    let open: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Open external link?")).textFont(15, .semibold)
                .accessibilityAddTraits(.isHeader)
            Text(link.isMail ? L("This link starts an email in your mail app. Only continue if you trust it.")
                             : L("This link goes to another website and opens in your browser. Only continue if you trust it."))
                .textFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(address).textFont(12, design: .monospaced).foregroundStyle(Color.inkFaint)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            .card(radius: Radius.md, fill: .sunken)
            .environment(\.layoutDirection, .leftToRight)
            HStack {
                Button(L("Copy Address")) { copyToPasteboard(link.url.absoluteString) }.buttonStyle(AppButtonStyle())
                Spacer()
                Button(L("Cancel"), action: cancel).buttonStyle(AppButtonStyle())
                    .keyboardShortcut(.cancelAction)
                // Not the default button: a question that comes up while the user types must not be
                // answered by their Return.
                Button(action: open) { Label(L("Open Link"), systemImage: "arrow.up.right") }
                    .buttonStyle(AppButtonStyle(kind: .primary))
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var address: AttributedString {
        var host = AttributedString(link.host)
        host.foregroundColor = Color.ink
        host.inlinePresentationIntent = .stronglyEmphasized
        return AttributedString(link.start) + host + AttributedString(link.rest)
    }
}

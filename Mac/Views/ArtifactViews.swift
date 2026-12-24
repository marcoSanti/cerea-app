import CereaCore
import SwiftUI
import WebKit

/// Something the assistant made. A page opens in the sealed view; everything else is shown as text.
struct ArtifactCard: View {
    let artifact: ArtifactState
    let open: () -> Void
    private var fold = Fold("shown")
    private var shown: Bool { fold.isOpen() }

    init(artifact: ArtifactState, open: @escaping () -> Void) {
        self.artifact = artifact
        self.open = open
    }

    private var page: Bool { artifact.kind == "html" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: page ? "macwindow" : "doc.plaintext").textFont(15).foregroundStyle(Color.inkMuted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: artifact.title).textFont(13, .medium).lineLimit(1).truncationMode(.tail)
                    Text(verbatim: artifact.complete ? artifact.language ?? artifact.kind : L("Writing…"))
                        .textFont(11).foregroundStyle(Color.inkFaint)
                }
                Spacer(minLength: 8)
                if page {
                    Button(L("Open"), action: open).disabled(!artifact.complete)
                } else {
                    Button(shown ? L("Hide") : L("Show")) { fold.set(!shown) }
                }
            }
            if shown && !page {
                if artifact.kind == "markdown" { MarkdownText(text: artifact.content, size: 13) }
                else { MonoBox(title: artifact.language ?? artifact.kind, text: artifact.content) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
        .accessibilityElement(children: .contain)
    }
}

/// An HTML artifact in a web view with no network, nothing of Cerea's and no way out.
struct ArtifactSheet: View {
    let artifact: ArtifactState
    let close: () -> Void
    @State private var failed = false
    @State private var progress = SealedWebView.Progress.loading

    private var refused: Bool {
        failed || !SealedPolicy.canSeal(webRTCSwitch: SealedWebView.hasWebRTCSwitch, hostList: SealedWebView.hasHostList)
    }

    private var problem: String? {
        switch progress {
        case .failed: L("This page didn't load.")
        case .stopped: L("This page stopped working. Close it and open it again.")
        default: nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: artifact.title).textFont(13, .semibold).lineLimit(1)
                Spacer()
                Button(L("Done"), action: close).keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            if refused {
                // Never an unsealed view in its place.
                Label(L("This Mac can't open pages safely, so this one stays closed."), systemImage: "lock.shield")
                    .textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                    .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    SealedPage(html: artifact.content, progress: { progress = $0 }) { failed = true }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                            .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.page)
                    } else if progress == .loading {
                        ProgressView(L("Opening…")).controlSize(.small)
                    }
                }
            }
        }
        .frame(minWidth: 640, idealWidth: 860, minHeight: 440, idealHeight: 620)
    }
}

private struct SealedPage: NSViewRepresentable {
    let html: String
    let progress: @MainActor (SealedWebView.Progress) -> Void
    let failed: @MainActor () -> Void

    /// A page that has not loaded by then is said not to have.
    private static let limit = Duration.seconds(20)

    @MainActor final class Holder {
        var sealed: SealedWebView?
        var closed = false
        /// Given up on before there was a view.
        var expired = false
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let holder = context.coordinator
        // Counted from here: making the view can be what never ends.
        Task { @MainActor in
            try? await Task.sleep(for: Self.limit)
            guard !holder.closed, holder.sealed?.progress ?? .loading == .loading else { return }
            holder.expired = holder.sealed == nil
            progress(.failed)
        }
        Task { @MainActor in
            guard let view = try? await SealedWebView.make(html: html, policy: SealedPolicy(kind: .artifact)) else { return failed() }
            guard !holder.closed, !holder.expired else { return view.close() }
            holder.sealed = view
            view.progressChanged = progress
            view.webView.frame = container.bounds
            view.webView.autoresizingMask = [.width, .height]
            container.addSubview(view.webView)
            view.load()
        }
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Holder) {
        coordinator.closed = true
        coordinator.sealed?.close()
        coordinator.sealed = nil
    }
}

import AppKit
import CereaCore
import SwiftUI

/// A tool's page under its row, as the web interface shows it (McpAppFrame.svelte): in the sealed web
/// view, with what it may reach said above it. What it asks for is asked here, outside the page.
struct McpAppCard: View {
    let app: LiveApp
    let store: MacStore
    /// Within `margin` of what is seen of the chat: only then is its page started.
    @State private var near = false

    private static let margin: CGFloat = 600

    private var held: McpAppView? { store.apps[app.id] }

    var body: some View {
        // A container of its own: the task runs also while there is nothing in it.
        VStack(alignment: .leading, spacing: 0) {
            if let held {
                McpAppBody(view: held, id: app.id, store: store, full: false).id(ObjectIdentifier(held))
            } else {
                Color.clear.frame(height: store.apps.height(app.id))
            }
        }
        .background(NearVisible(margin: Self.margin) { now in
            near = now
            store.apps.seen(app.id, near: now)
        })
        .onGeometryChange(for: CGFloat.self, of: { (proxy: GeometryProxy) -> CGFloat in proxy.size.height },
                          action: { (height: CGFloat) in store.apps.remember(height: height, of: app.id) })
        .task(id: McpAppStart(app: app, near: near, running: held != nil)) {
            if near { store.apps.start(app, chat: store.selection, make: store.chatActions.appSession) }
        }
        .onDisappear {
            near = false
            store.apps.seen(app.id, near: false)
        }
    }
}

private struct McpAppStart: Equatable {
    var app: LiveApp
    var near: Bool
    var running: Bool
}

/// Tells whether it lies within `margin` of the visible part of the scroll view around it; true
/// where there is none.
private struct NearVisible: NSViewRepresentable {
    let margin: CGFloat
    let changed: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> NearProbe { NearProbe(margin: margin, changed: changed) }

    func updateNSView(_ view: NearProbe, context: Context) {
        view.changed = changed
        view.check()
    }
}

private final class NearProbe: NSView {
    private let margin: CGFloat
    var changed: @MainActor (Bool) -> Void
    private var told: Bool? = nil
    private var observers: [NSObjectProtocol] = []

    init(margin: CGFloat, changed: @escaping @MainActor (Bool) -> Void) {
        self.margin = margin
        self.changed = changed
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        told = nil
        guard window != nil else { return }
        if let scroll = enclosingScrollView {
            // Scrolled, resized, or moved by what grows above.
            scroll.contentView.postsBoundsChangedNotifications = true
            watch(NSView.boundsDidChangeNotification, scroll.contentView)
            if let document = scroll.documentView { watch(NSView.frameDidChangeNotification, document) }
        }
        check()
    }

    private func watch(_ name: Notification.Name, _ object: NSView) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        })
    }

    /// Looks once the layout under way is done.
    func check() {
        DispatchQueue.main.async { [weak self] in self?.look() }
    }

    private func look() {
        guard window != nil else { return }
        var near = true
        if let clip = enclosingScrollView?.contentView {
            let mine: NSRect = convert(bounds, to: clip)
            near = mine.maxY >= clip.bounds.minY - margin && mine.minY <= clip.bounds.maxY + margin
        }
        if near != told {
            told = near
            changed(near)
        }
    }
}

/// The page that fills the window, over everything else.
struct McpAppFullScreen: View {
    let store: MacStore

    var body: some View {
        if let id = store.apps.fullScreen, let view = store.apps[id] {
            McpAppBody(view: view, id: id, store: store, full: true)
                .background(Color.surface)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
        }
    }
}

private struct McpAppBody: View {
    let view: McpAppView
    let id: String
    let store: MacStore
    let full: Bool
    @State private var details = false
    @Environment(\.colorScheme) private var colorScheme

    private var session: McpAppSession { view.session }
    private var server: String { session.app.app.server }
    /// The other place shows the page: the card while it fills the window, and the reverse.
    private var away: Bool { full != session.fullScreen }

    var body: some View {
        Group {
            if !McpAppView.canSeal || view.failed || session.phase == .unsealable {
                Label(L("The view from \(server) can't be shown safely on this Mac."), systemImage: "lock.shield")
                    .textFont(12).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            } else if session.phase != .unavailable {
                cardView
            }
        }
        .task(id: McpAppSync(generation: session.generation, phase: session.phase)) {
            session.setTheme(dark: colorScheme == .dark)
            // Not ended by the card scrolling away, or by the change it makes itself.
            Task { await view.sync() }
        }
        .onChange(of: colorScheme) { session.setTheme(dark: colorScheme == .dark) }
        .onChange(of: session.fullScreen) { _, on in store.apps.setFullScreen(id, on, byUser: false) }
    }

    private var cardView: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            reach
            if !away, let ask = session.asks.first {
                McpAppApproval(session: session, ask: ask, server: server)
                    .background(AskAnchor(id: "app/\(id)/\(ask.id)"))
                    .id(ask.id)
            }
            if session.suggested {
                Text(L("\(server) suggested a message. It is above your message box.")).textFont(12)
                    .foregroundStyle(Color.brand).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
            page
            if session.hasProblem { problems }
        }
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: full ? 0 : Radius.md))
        .overlay {
            if !full && session.app.app.prefersBorder != false {
                RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Color.line)
            }
        }
        .modifier(LinkQuestion(link: linkBinding, open: { url in
            session.linkAnswered(true)
            store.actions.openLink(url)
        }))
    }

    /// What the page may contact, and what of its wishes is left out.
    @ViewBuilder private var reach: some View {
        if !session.domains.isEmpty {
            let list = session.domains.joined(separator: ", ")
            Text(L("This view can contact: \(list)")).textFont(11).foregroundStyle(Color.inkFaint)
                .lineLimit(1).truncationMode(.tail).help(list)
                .padding(.horizontal, 10).padding(.bottom, 4)
        }
        if session.framesLeftOut {
            Text(L("Frames from other sites aren't shown in this view.")).textFont(11).foregroundStyle(Color.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.bottom, 4)
        }
    }

    private var linkBinding: Binding<ExternalLink?> {
        Binding(get: { away ? nil : session.link }, set: { if $0 == nil && !away { session.linkAnswered(false) } })
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(L("Interactive view from \(server)")).textFont(12).foregroundStyle(Color.inkFaint)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            let label = session.fullScreen ? L("Close Full Screen") : L("Full Screen")
            Button {
                store.apps.setFullScreen(id, !session.fullScreen, byUser: true)
            } label: {
                Image(systemName: full ? "xmark" : "arrow.up.left.and.arrow.down.right").textFont(11)
                    .padding(4)
            }
            .buttonStyle(QuietButtonStyle())
            .keyboardShortcut(full ? KeyboardShortcut.cancelAction : nil)
            .help(label)
            .accessibilityLabel(label)
            .disabled(session.phase != .ready)
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 3)
    }

    @ViewBuilder private var page: some View {
        if session.phase == .closed {
            closed
        } else if away {
            Color.clear.frame(height: CGFloat(session.height))
        } else if let web = view.web {
            webArea(web)
        } else {
            note(L("Loading the view…"))
        }
    }

    @ViewBuilder private var closed: some View {
        switch session.closedBy {
        case .flooding?:
            note(L("The view sent too much and was closed."))
        case .stopping?:
            VStack(spacing: 0) {
                note(L("The view stopped working."))
                Button(L("Reload View")) { session.reload() }.buttonStyle(AppButtonStyle())
                    .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: pageMaxHeight)
        default:
            note(L("The view tried to reach outside its own area and was closed."))
        }
    }

    private var escape: (@MainActor () -> Void)? {
        guard full else { return nil }
        let store = store
        let id = id
        return { store.apps.setFullScreen(id, false, byUser: true) }
    }

    private var pageHeight: CGFloat? { full ? nil : CGFloat(session.height) }
    private var pageMaxHeight: CGFloat? { full ? CGFloat.infinity : nil }

    private func webArea(_ web: SealedWebView) -> some View {
        let through: Bool = !full && session.measured
        let area = McpAppWeb(web: web, scrollsThrough: through, escape: escape)
            .frame(maxWidth: .infinity, maxHeight: pageMaxHeight)
            .frame(height: pageHeight)
        return area
            .onGeometryChange(for: CGSize.self, of: { (proxy: GeometryProxy) -> CGSize in proxy.size }, action: { (size: CGSize) in
                session.setSize(width: Double(size.width), height: Double(size.height))
            })
            .accessibilityLabel(L("\(server) view"))
    }

    private func note(_ text: String) -> some View {
        Text(text).textFont(12).foregroundStyle(Color.inkFaint).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: pageMaxHeight).padding(.vertical, 24).padding(.horizontal, 12)
    }

    private var problems: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(details ? L("Hide Details") : L("Show Details")) { details.toggle() }
                .buttonStyle(.link).textFont(11)
            if details {
                Text(L("This view reported problems. Copy them if you ask an administrator for help."))
                    .textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(verbatim: session.diagnosticsText).textFont(11, design: .monospaced)
                        .foregroundStyle(Color.inkMuted).selectableWhenPointed()
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 130)
                .fixedSize(horizontal: false, vertical: true)
                .card(radius: Radius.md, fill: .sunken)
                HStack(spacing: 8) {
                    Button(L("Copy")) { copyToPasteboard(session.diagnosticsText) }.buttonStyle(AppButtonStyle())
                    Button(L("Reload View")) { session.reload() }.buttonStyle(AppButtonStyle())
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

private struct McpAppSync: Equatable {
    var generation: Int
    var phase: McpAppSession.Phase
}

/// The most of a call's arguments that stands on screen without scrolling.
private let argumentsHeight: CGFloat = 120

/// The question about a call of the page, outside it. No key answers it: a page can't time one.
private struct McpAppApproval: View {
    let session: McpAppSession
    let ask: McpAppAsk
    let server: String
    /// The arguments don't fit the box.
    @State private var tall = false

    private var arguments: some View {
        ScrollView {
            Text(verbatim: ask.arguments).textFont(11, design: .monospaced).selectableWhenPointed()
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .onGeometryChange(for: Bool.self, of: { (proxy: GeometryProxy) -> Bool in proxy.size.height > argumentsHeight },
                                  action: { (more: Bool) in tall = more })
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxHeight: argumentsHeight)
        .fixedSize(horizontal: false, vertical: true)
        .card(radius: Radius.md, fill: .sunken)
    }

    private var buttons: some View {
        Flow(spacing: 8) {
            if ask.whole {
                Button(L("Allow Once")) { session.answer(ask.id, .once) }
                    .buttonStyle(AppButtonStyle(kind: .primary)).disabled(!session.armed)
                Button(L("Allow This Tool for the Rest of the Chat")) { session.answer(ask.id, .conversation) }
                    .buttonStyle(AppButtonStyle()).disabled(!session.armed)
            }
            Button(L("Deny")) { session.answer(ask.id, .deny) }.buttonStyle(AppButtonStyle())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L("The view from \(server) wants to call \(ask.tool).")).textFont(13)
                    .fixedSize(horizontal: false, vertical: true)
                if session.asks.count > 1 {
                    Text(verbatim: "+\(session.asks.count - 1)").textFont(11).foregroundStyle(Color.inkFaint)
                }
            }
            Text(L("Arguments")).textFont(11, .semibold).foregroundStyle(Color.inkMuted)
            arguments
            if !ask.whole {
                Text(L("These arguments are too long to show in full, so this call can only be denied."))
                    .textFont(12).fixedSize(horizontal: false, vertical: true)
            } else if tall {
                Text(L("There is more below. Scroll to read all of the arguments."))
                    .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.warn.opacity(0.08))
        .accessibilityElement(children: .contain)
    }
}

/// The session's web view, moved to whichever place shows it: moving it does not load it again.
private struct McpAppWeb: NSViewRepresentable {
    let web: SealedWebView
    let scrollsThrough: Bool
    let escape: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        web.setScrollThrough(scrollsThrough)
        web.onEscape(escape)
        guard let view = web.webView else { return }
        if view.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
    }
}

struct McpAppSuggestionChip: View {
    let suggestion: McpAppSuggestion
    let store: MacStore
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("\(suggestion.from) suggests a message:")).textFont(12, .medium)
                // Cut at three lines' height: marks piled on a letter would reach over what is around.
                Text(verbatim: suggestion.text).textFont(12).lineLimit(3)
                    .frame(maxHeight: 52 * scale, alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .clipped()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L("Insert")) {
                let key = store.selection
                let draft = store.drafts[key]
                let kept = String(draft.reversed().drop(while: \.isWhitespace).reversed())
                store.drafts[key] = kept.isEmpty ? suggestion.text : kept + "\n\n" + suggestion.text
                store.apps.dismissSuggestion()
                store.focusComposer += 1
            }
            .buttonStyle(AppButtonStyle())
            Button(L("Dismiss")) { store.apps.dismissSuggestion() }.buttonStyle(AppButtonStyle())
        }
        .padding(10)
        .card(radius: Radius.md)
    }
}

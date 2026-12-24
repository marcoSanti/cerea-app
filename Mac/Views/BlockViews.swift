import AppKit
import CereaCore
import ImageIO
import SwiftUI

struct BlockView: View {
    let block: BlockState
    let messageID: String
    let streaming: Bool
    var retryBlocked = false
    @Bindable var store: MacStore
    @Environment(\.showArtifact) private var show

    private var actions: MacActions { store.actions }

    var body: some View {
        switch block {
        case .markdown(let text): MarkdownText(text: text, streaming: streaming)
        case .reasoning(let reasoning): ReasoningView(state: reasoning)
        case .tool(let tool): ToolRow(tool: tool)
        case .sources(let sources): SourcesView(sources: sources)
        case .images(let images): ImagesView(images: images, actions: actions)
        case .files(let files): FilesView(files: files, actions: actions)
        case .artifact(let artifact): ArtifactCard(artifact: artifact) { show(artifact) }
        case .subAgent(let agent): SubAgentView(agent: agent)
        case .task(let task): TaskView(task: task)
        case .approval(let approval): ApprovalCard(approval: approval, actions: actions)
        case .question(let question):
            QuestionCard(question: question, actions: actions,
                         draft: Binding(get: { store.answers[question.id] ?? AnswerDraft() },
                                        set: { store.answers[question.id] = $0 }))
        case .failure(let failure): FailureView(failure: failure, blocked: retryBlocked) { actions.retry(messageID) }
        case .stopped:
            Label(L("Stopped"), systemImage: "stop.circle").textFont(12).foregroundStyle(Color.inkFaint)
        case .compaction(let running):
            HStack(spacing: 6) {
                if running { LiveDot(color: .inkFaint) }
                // The web's words.
                Text(running ? L("Summarizing earlier messages…") : L("Earlier messages were summarized for the assistant"))
                    .textFont(12).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A quiet line that opens to show more.
struct FoldRow<Header: View, Content: View>: View {
    var startsOpen: Bool
    var opens: Bool
    var label: Header
    var content: Content
    private var fold = Fold("fold")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var open: Bool { fold.isOpen(startsOpen) }

    init(startsOpen: Bool = false, opens: Bool = true, @ViewBuilder label: () -> Header, @ViewBuilder content: () -> Content) {
        self.startsOpen = startsOpen
        self.opens = opens
        self.label = label()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { fold.set(!open) }
            } label: {
                HStack(spacing: 6) {
                    label
                    if opens {
                        Image(systemName: "chevron.right").textFont(9, .semibold)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .foregroundStyle(Color.inkMuted)
                .padding(.vertical, 2).padding(.horizontal, 6)
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.leading, -6)
            .disabled(!opens)
            .accessibilityValue(opens ? (open ? L("Expanded") : L("Collapsed")) : "")
            if open && opens { content }
        }
    }
}

struct ReasoningView: View {
    let state: ReasoningState
    var body: some View {
        FoldRow(startsOpen: state.startsOpen, opens: !state.text.isEmpty) {
            if state.running {
                LiveDot(color: .inkFaint)
                Text(L("Thinking…")).textFont(12)
            } else {
                Image(systemName: "brain").textFont(11)
                Text(state.seconds.map { L("Thought for \($0) s") } ?? L("Thought process")).textFont(12)
            }
        } content: {
            MarkdownText(text: state.text, size: 12, color: .inkMuted)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Color.line).frame(width: 2) }
        }
    }
}

struct RunIcon: View {
    let state: RunState
    var idle: String = "wrench.and.screwdriver"
    var body: some View {
        switch state {
        case .running: ProgressView().controlSize(.mini).accessibilityLabel(L("Running"))
        case .waiting: Image(systemName: "hand.raised").foregroundStyle(Color.warn).accessibilityLabel(L("Waiting for you"))
        case .done: Image(systemName: idle).accessibilityLabel(L("Done"))
        case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.danger).accessibilityLabel(L("Failed"))
        }
    }
}

private func toolVerb(_ state: RunState) -> String {
    switch state {
    case .running: L("Using")
    case .waiting: L("Waiting to use")
    case .done: L("Used")
    case .failed: L("Failed to use")
    }
}

struct ToolRow: View {
    let tool: ToolCallState
    var body: some View {
        FoldRow(startsOpen: tool.startsOpen, opens: tool.arguments != nil || tool.result != nil) {
            RunIcon(state: tool.state).textFont(11).frame(width: 14)
            Text(toolVerb(tool.state)).textFont(12).fixedSize()
            Text(verbatim: tool.name).textFont(11, design: .monospaced)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.hoverFill, in: RoundedRectangle(cornerRadius: 4))
                .lineLimit(1)
            if let summary = tool.summary {
                Text(verbatim: summary).textFont(12).foregroundStyle(Color.inkFaint).lineLimit(1).truncationMode(.tail)
            }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                if let arguments = tool.arguments { MonoBox(title: L("Arguments"), text: arguments).foldPlace("arguments") }
                if let result = tool.result { MonoBox(title: L("Result"), text: result).foldPlace("result") }
            }
        }
    }
}

/// Raw text, shown whole: wrapped, selectable, with a copy button.
struct MonoBox: View {
    let title: String
    let text: String
    /// Long results fold after this many lines or many characters; approvals pass nil and show everything.
    var lines: Int?
    private var fold = Fold("all")

    init(title: String, text: String, lines: Int? = 14) {
        self.title = title
        self.text = text
        self.lines = lines
    }

    var body: some View {
        let short = fold.isOpen() ? nil : lines.flatMap { FoldedText.preview(text, lines: $0) }
        let folded = short != nil
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).textFont(11, .medium).foregroundStyle(Color.inkFaint)
                Spacer()
                CopyButton(text: text, label: L("Copy"))
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.top, 2)
            Text(verbatim: short ?? text)
                .textFont(11, design: .monospaced).lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.bottom, 8)
            if folded {
                Button(L("Show All")) { fold.set(true) }
                    .buttonStyle(.link).textFont(11).padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
        .card(radius: Radius.md, fill: .sunken)
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct SourcesView: View {
    let sources: [SourceState]
    @Environment(\.openURL) private var openURL

    var body: some View {
        Flow(spacing: 6) {
            ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                Button { openURL(source.url) } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: "\(index + 1)").textFont(10, .semibold).foregroundStyle(Color.inkFaint)
                        Text(verbatim: source.url.host() ?? source.title).textFont(11, .medium).lineLimit(1)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.hoverFill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(source.title + "\n" + source.url.absoluteString)
                .accessibilityLabel(L("Source \(index + 1): \(source.title)"))
                .accessibilityAddTraits(.isLink)
            }
        }
    }
}

/// A picture decoded once, off the main thread, and kept by its id.
struct CachedImage<Placeholder: View>: View {
    let id: String
    let data: Data?
    var fill = true
    @ViewBuilder let placeholder: Placeholder
    @State private var picture: NSImage?

    private static var cache: NSCache<NSString, NSImage> { PictureCache.shared }

    var body: some View {
        Group {
            if let picture = picture ?? Self.cache.object(forKey: id as NSString) {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                placeholder
            }
        }
        .task(id: data == nil ? "" : id) {
            guard let data, Self.cache.object(forKey: id as NSString) == nil else { return }
            let decoded = await Task.detached { () -> CGImage? in
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 720,
                               kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
                return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
            }.value
            guard let decoded else { return }
            let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
            Self.cache.setObject(image, forKey: id as NSString)
            picture = image
        }
    }
}

enum PictureCache {
    nonisolated(unsafe) static let shared: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()
}

struct ImagesView: View {
    let images: [ImageState]
    let actions: MacActions

    var body: some View {
        Flow(spacing: 8) {
            ForEach(images) { image in
                CachedImage(id: image.id, data: image.data) {
                    Image(systemName: "photo").textFont(22).foregroundStyle(Color.inkFaint)
                }
                .frame(width: 180, height: 124)
                .background(Color.sunken)
                .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(Color.line))
                .help(image.name)
                .contentShape(Rectangle())
                .onTapGesture { if image.available { actions.openFile(image.id) } }
                .overlay(alignment: .bottomTrailing) {
                    if image.available {
                        IconButton(symbol: "arrow.down.circle", label: L("Save \(image.name)"), size: 13) { actions.saveFile(image.id) }
                            .background(Color.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: Radius.sm))
                            .padding(5)
                    }
                }
                .contextMenu { FileMenu(id: image.id, actions: actions).disabled(!image.available) }
                .accessibilityAction { if image.available { actions.openFile(image.id) } }
                .accessibilityElement()
                .accessibilityAction(named: L("Save File…")) { if image.available { actions.saveFile(image.id) } }
                .accessibilityLabel(image.name)
                .accessibilityAddTraits(.isImage)
            }
        }
    }
}

struct FileChip: View {
    let name: String
    let detail: String
    var symbol = "doc.text"
    var thumbnail: Data? = nil
    var problem: String? = nil
    var remove: (() -> Void)? = nil
    var save: (() -> Void)? = nil
    /// What the thumbnail is kept by.
    var key: String? = nil
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let thumbnail {
                    CachedImage(id: key ?? "chip/" + name + "/\(thumbnail.count)", data: thumbnail) { Color.clear }
                } else {
                    Image(systemName: problem == nil ? symbol : "exclamationmark.triangle")
                        .textFont(14).foregroundStyle(problem == nil ? Color.inkMuted : Color.danger)
                }
            }
            .frame(width: 30, height: 30)
            .background(Color.hoverFill)
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).textFont(12, .medium).lineLimit(1).truncationMode(.middle)
                // A problem is read whole, on as many lines as it takes.
                if let problem {
                    Text(verbatim: problem).textFont(10).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 190 * scale, alignment: .leading)
                } else {
                    Text(verbatim: detail).textFont(10).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
            }
            .frame(maxWidth: 190 * scale, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            if let save { IconButton(symbol: "arrow.down.circle", label: L("Save \(name)"), size: 12, action: save) }
            if let remove {
                IconButton(symbol: "xmark", label: L("Remove \(name)"), size: 9, action: remove)
            }
        }
        .padding(.vertical, 5).padding(.leading, 5).padding(.trailing, remove == nil && save == nil ? 11 : 3)
        .card(radius: 10)
        .help(name)
    }
}

struct FileMenu: View {
    let id: String
    let actions: MacActions
    var body: some View {
        Button(L("Open File")) { actions.openFile(id) }
        Button(L("Save File…")) { actions.saveFile(id) }
    }
}

struct FilesView: View {
    let files: [FileState]
    var alignment: HorizontalAlignment = .leading
    let actions: MacActions
    var body: some View {
        Flow(spacing: 8, alignment: alignment) {
            ForEach(files) { file in
                if file.available {
                    FileChip(name: file.name, detail: file.detail, save: { actions.saveFile(file.id) })
                        .contentShape(Rectangle())
                        .onTapGesture { actions.openFile(file.id) }
                        .contextMenu { FileMenu(id: file.id, actions: actions) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { actions.openFile(file.id) }
                        .accessibilityAction(named: L("Save File…")) { actions.saveFile(file.id) }
                } else {
                    FileChip(name: file.name, detail: file.detail)
                }
            }
        }
    }
}

private func stateWord(_ state: RunState) -> String {
    switch state {
    case .running: L("Running")
    case .waiting: L("Waiting for you")
    case .done: L("Done")
    case .failed: L("Failed")
    }
}

struct SubAgentView: View {
    let agent: SubAgentState
    private var fold = Fold("agent")
    private var open: Bool { fold.isOpen(agent.startsOpen) }

    init(agent: SubAgentState) { self.agent = agent }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { fold.set(!open) } label: {
                HStack(spacing: 8) {
                    RunIcon(state: agent.state, idle: "person.2").textFont(12).frame(width: 16)
                    Text(verbatim: agent.title).textFont(13, .medium).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(stateWord(agent.state)).textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
                    Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
            if open {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(agent.steps) { ToolRow(tool: $0).foldPlace($0.id) }
                    if let report = agent.report { MarkdownText(text: report, size: 13).padding(.top, 4) }
                    if agent.steps.isEmpty && agent.report == nil {
                        Text(agent.state == .running ? L("Working…") : L("No steps to show."))
                            .textFont(12).foregroundStyle(Color.inkFaint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        }
        .card(radius: Radius.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TaskView: View {
    let task: TaskCardState
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RunIcon(state: task.state, idle: "checkmark.circle").textFont(13).frame(width: 16, height: 17)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title).textFont(13, .medium).fixedSize(horizontal: false, vertical: true)
                if let detail = task.detail {
                    Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(stateWord(task.state)).textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
        .accessibilityElement(children: .combine)
    }
}

struct FailureView: View {
    let failure: FailureState
    /// A reply is being written: nothing is tried again until it is done.
    var blocked = false
    let retry: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").textFont(14).foregroundStyle(Color.danger)
            VStack(alignment: .leading, spacing: 3) {
                Text(failure.title ?? L("The reply failed")).textFont(13, .semibold)
                Text(verbatim: failure.reason).textFont(12).foregroundStyle(Color.inkMuted)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if failure.canRetry {
                    Button(L("Try Again"), action: retry).buttonStyle(AppButtonStyle()).padding(.top, 6)
                        .disabled(blocked)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md, fill: .dangerSubtle, stroke: .danger.opacity(0.3))
    }
}

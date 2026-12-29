import AppKit
import CereaCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct BlockView: View {
    let block: BlockState
    let messageID: String
    let streaming: Bool
    var retryBlocked = false
    @Bindable var store: MacStore
    @Environment(\.showArtifact) private var show
    @Environment(\.agentContext) private var agent

    /// In a session an answer goes to that session.
    private var actions: MacActions {
        var actions = store.actions
        if let ref = agent?.ref {
            let store = store
            actions.answer = { store.agentsActions?.answer($0, action: $1, values: $2, of: ref) }
        }
        return actions
    }

    var body: some View {
        shown.selectablePart(enabled: !divided)
    }

    /// Long texts are divided into parts of their own.
    private var divided: Bool {
        switch block {
        case .markdown, .reasoning, .compaction, .subAgent: true
        default: false
        }
    }

    @ViewBuilder private var shown: some View {
        switch block {
        case .markdown(let text): SmoothMarkdown(text: text, streaming: streaming)
        case .reasoning(let reasoning): ReasoningView(state: reasoning)
        case .tool(let tool): ToolRow(tool: tool).environment(\.toolMessage, messageID)
        case .app(let app): McpAppCard(app: app, store: store).id(app.id)
        case .shown(let file): ShownFileCard(file: file, store: store)
        case .sources(let sources): SourcesView(sources: sources)
        case .images(let images): MadePicturesView(images: images, actions: actions)
        case .files(let files): MadeFilesView(files: files, actions: actions)
        case .artifact(let artifact): ArtifactCard(artifact: artifact, store: store) { show(artifact) }
        case .edited(let artifact): EditedCard(artifact: artifact) { show(artifact) }
        case .subAgent(let agent): SubAgentView(agent: agent)
        case .task(let task):
            if task.session != nil, agent == nil { AgentSessionCard(task: task, messageID: messageID, store: store) }
            else { TaskView(task: task) }
        case .memory(let memory): MemoryCard(memory: memory)
        case .approval(let approval): ApprovalCard(approval: approval, actions: actions)
        case .question(let question):
            QuestionCard(question: question, actions: actions,
                         draft: Binding(get: { store.answers[question.id] ?? AnswerDraft() },
                                        set: { store.answers[question.id] = $0 }))
        case .failure(let failure):
            ReplyFailure(failure: failure, messageID: messageID, blocked: retryBlocked, actions: actions, store: store)
        case .stopped:
            Label(L("Stopped"), systemImage: "stop.circle").textFont(12).foregroundStyle(Color.inkFaint)
        case .note(let note): LiveNoteLine(note: note)
        case .compaction(let running, let summary): CompactionNote(running: running, summary: summary)
        case .waiting(let until, let reason): WaitingBanner(until: until, reason: reason, messageID: messageID)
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
            FindableText(text: AttributedString(short ?? text))
                .textFont(11, design: .monospaced).lineSpacing(2)
                .selectableWhenPointed()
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

/// A picture's width over its height, from its header alone, so that its place has the right shape
/// before it is decoded.
enum PictureShape {
    nonisolated(unsafe) private static let kept = NSCache<NSString, NSNumber>()

    static func of(id: String, data: Data?) -> CGFloat? {
        if let held = kept.object(forKey: id as NSString) { return CGFloat(held.doubleValue) }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0 else { return nil }
        // 5 to 8: shown turned by a quarter.
        let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let shape = turned ? height / width : width / height
        kept.setObject(NSNumber(value: shape), forKey: id as NSString)
        return CGFloat(shape)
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
    /// More about the file, read whole.
    var note: String? = nil
    var noteWarns = false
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
                if let note {
                    Text(verbatim: note).textFont(10).foregroundStyle(noteWarns ? Color.warn : Color.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 190 * scale, alignment: .leading)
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
                    FileChip(name: file.name, detail: file.detail, note: file.note, noteWarns: file.noteWarns,
                             save: { actions.saveFile(file.id) })
                        .contentShape(Rectangle())
                        .onTapGesture { actions.openFile(file.id) }
                        .contextMenu { FileMenu(id: file.id, actions: actions) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { actions.openFile(file.id) }
                        .accessibilityAction(named: L("Save File…")) { actions.saveFile(file.id) }
                } else {
                    FileChip(name: file.name, detail: file.detail, note: file.note, noteWarns: file.noteWarns)
                }
            }
        }
    }
}

/// Files the assistant made: one card for each, as wide as an artifact's.
struct MadeFilesView: View {
    let files: [FileState]
    let actions: MacActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files) { file in
                MadeFileCard(file: file) { actions.openFile(file.id) }
                    .contextMenu { if file.available { FileMenu(id: file.id, actions: actions) } }
            }
        }
    }
}

/// A click anywhere opens the file in the panel, which saves it too.
struct MadeFileCard: View {
    let file: FileState
    let open: () -> Void

    private var ending: String { (file.name as NSString).pathExtension }
    private var kind: String? { ending.isEmpty ? nil : UTType(filenameExtension: ending)?.localizedDescription }
    private var symbol: String {
        switch ending.lowercased() {
        case "xlsx", "xls", "ods", "csv", "tsv": "tablecells"
        case "pptx", "ppt", "odp": "rectangle.on.rectangle"
        case "pdf": "doc.richtext"
        case "zip", "tar", "gz": "doc.zipper"
        case "mp3", "wav", "m4a", "ogg": "waveform"
        case "mp4", "mov", "webm": "film"
        case "png", "jpg", "jpeg", "gif", "webp", "svg": "photo"
        default: "doc.text"
        }
    }

    private var detail: String { [kind, file.detail].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: symbol).textFont(15).foregroundStyle(Color.inkMuted).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: (file.name as NSString).lastPathComponent)
                        .textFont(13, .medium).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                Spacer(minLength: 8)
                if file.available { Image(systemName: "sidebar.right").textFont(12).foregroundStyle(Color.inkFaint) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!file.available)
        .card(radius: Radius.md)
        .help(file.name)
        .accessibilityLabel(file.available ? L("Open \(file.name)") : file.name)
        .accessibilityValue(detail)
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
                    .selectableWhenPointed()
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

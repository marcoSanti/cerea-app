#if DEBUG
import AppKit
import CereaCore
import Foundation

/// A chat that made one of each: artifacts of every kind and files, built from messages as the
/// server gives them.
enum SampleArtifacts {
    static let chat = "artifacts"
    static let writingChat = "artifacts-writing"

    private static let notes = """
    # Release notes, 2.4

    ## What is new
    - Retries back off and stop after **five** tries.
    - The dashboard loads in under two seconds.

    ## What changes for you
    1. Old API keys stop working on 1 March.
    2. Exports are now UTF-8.

    | Area | Before | After |
    | --- | --- | --- |
    | Dashboard | 9 s | 1.8 s |
    | Export | One request at a time, and a long one held up all the others | Several at once, each with its own progress |
    | Search | Titles only | Titles, messages and the text of attached documents, in every project you can open |
    """

    private static let script = """
    import pathlib

    def rename(folder: str, prefix: str = "trip") -> int:
        \"\"\"Renames the photos of a folder by date.\"\"\"
        photos = sorted(pathlib.Path(folder).glob("*.jpg"), key=lambda p: p.stat().st_mtime)
        for number, photo in enumerate(photos, start=1):
            photo.rename(photo.with_name(f"{prefix}-{number:03}.jpg"))
        return len(photos)  # how many were renamed
    """

    private static let tiers = """
    Plan,Users,Price per month,Support
    Free,3,0,Community
    Team,25,49,"Email, next day"
    Business,200,299,"Email and chat"
    Enterprise,5000,1900,Named contact
    """

    private static let logo = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 160"><rect width="240" height="160" rx="16" fill="#eff6ff"/>\
    <circle cx="80" cy="80" r="44" fill="#2563eb"/><path d="M130 120 L170 40 L210 120 Z" fill="#f59e0b"/></svg>
    """

    private static let flow = """
    graph LR
      A[Request] --> B{In the cache?}
      B -- yes --> C[Answer]
      B -- no --> D[Database] --> C
    """

    private static let deck = """
    ---
    title: Quarterly review
    ---
    # Quarterly review
    What moved in the last three months

    ---
    ## Speed
    - Dashboard: 9 s to 1.8 s
    - Search: 2 s to 300 ms
    """

    private static let page = """
    <!doctype html><html><body style="font-family: system-ui; padding: 24px">
    <h1>Offsite plan</h1><p>Two days, twelve users, one room.</p><button onclick="this.textContent='Booked'">Book</button>
    </body></html>
    """

    private static let counter = """
    export default function Counter() {
      const [count, setCount] = React.useState(0)
      return <div className="p-6"><button className="rounded bg-blue-600 px-4 py-2 text-white" onClick={() => setCount(count + 1)}>Clicked {count} times</button></div>
    }
    """

    private static func part(_ id: String, _ identifier: String, _ type: String, _ title: String, _ text: String,
                             language: String? = nil, complete: Bool = true) -> [String: Any] {
        var part: [String: Any] = ["id": id, "type": "artifact", "identifier": identifier, "operation": "create",
                                   "artifactType": type, "title": title, "text": text, "complete": complete]
        if let language { part["language"] = language }
        return part
    }

    private static func file(_ name: String, _ version: Int) -> [String: Any] {
        ["type": "file", "id": "f-\(name)-\(version)", "afterPart": 0,
         "file": ["name": name, "fileId": "file-\(name)", "versionId": "\(name)-v\(version)"]]
    }

    private static func messages(writing: Bool) -> [[String: Any]] {
        if writing {
            return [["id": "w-a", "role": "assistant", "status": "running", "parts": [
                part("w-p", "offsite", "html", "Offsite plan", String(page.prefix(130)), complete: false),
            ]]]
        }
        let first: [[String: Any]] = [
            part("p1", "notes", "markdown", "Release notes, 2.4", notes),
            part("p2", "rename", "code", "rename_photos.py", script, language: "python"),
            part("p3", "tiers", "table", "Pricing tiers", tiers),
            part("p4", "mark", "svg", "Launch mark", logo),
            part("p5", "cache", "mermaid", "How a request is answered", flow),
            part("p6", "review", "slides", "Quarterly review", deck),
            part("p7", "offsite", "html", "Offsite plan", page),
            part("p8", "counter", "react", "Click counter", counter),
        ]
        let change: [String: Any] = ["id": "p9", "type": "artifact", "identifier": "notes", "operation": "update",
                                     "complete": true, "text": "",
                                     "edits": [["old": "under two seconds", "new": "1.8 seconds"]]]
        return [
            ["id": "a1", "role": "assistant", "status": "done", "parts": first,
             "updates": [file("forecast.pdf", 1), file("timeline.png", 1), file("orders.csv", 1),
                         file("brief.docx", 1), file("budget.docx", 1)]],
            ["id": "a2", "role": "assistant", "status": "done", "parts": [change], "updates": [file("forecast.pdf", 2)]],
        ]
    }

    private static func state(writing: Bool) -> TranscriptState {
        var items = ChatItems()
        var shown: [MessageState] = []
        for raw in messages(writing: writing) {
            guard let data = try? JSONSerialization.data(withJSONObject: raw),
                  let message = try? JSONDecoder().decode(Message.self, from: data) else {
                assertionFailure("a sample message does not decode")
                continue
            }
            let refs = items.apply(message)
            var blocks: [BlockState] = []
            for part in message.parts {
                guard let ref = refs[part.id], let version = items.artifact(ref.identifier)?.version(ref.version) else { continue }
                blocks.append(.artifact(ArtifactState(
                    id: message.id + "/" + part.id, identifier: ref.identifier, version: ref.version, title: version.title,
                    kind: version.type.rawValue, language: version.language, content: version.content, complete: version.complete)))
            }
            if !writing && message.id == "a1" {
                shown.append(MessageState(id: "u1", role: .user,
                                          blocks: [.markdown("Put the launch material together.")]))
                blocks.insert(.markdown("Here is the material, one piece for each part of the launch."), at: 0)
            }
            if message.id == "a2" {
                shown.append(MessageState(id: "u2", role: .user, blocks: [.markdown("Give the exact loading time.")]))
            }
            shown.append(MessageState(id: message.id, role: .assistant, blocks: blocks, model: "GPT-OSS 120B", streaming: writing))
        }
        var state = TranscriptState(messages: shown)
        state.items = items
        return state
    }

    static var transcript: TranscriptState { state(writing: false) }
    static var writing: TranscriptState { state(writing: true) }

    /// The server's PDF of a sample Office file: one has it, the other none.
    static func preview(for version: String) -> OfficePreview.Answer {
        guard version.hasPrefix("brief"), let url = url(for: "forecast.pdf") else { return .failed }
        return .made(url)
    }

    /// A sample file's content, written when it is first asked for.
    static func url(for name: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cerea-sample-files")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent((name as NSString).lastPathComponent)
        let data: Data? = switch (name as NSString).pathExtension {
        case "pdf": pdf()
        case "png": Samples.picture(.systemTeal, .systemIndigo)
        case "csv": Data(("Order,Customer,Total\n" + (1...400).map { "\($0),Customer \($0 % 37),\($0 * 7 % 911)" }
            .joined(separator: "\n")).utf8)
        case "docx": word()
        default: Data("Sample".utf8)
        }
        guard let data, (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    private static func word() -> Data? {
        let text = NSAttributedString(string: "Budget\n\nTravel, rooms and material for the launch.",
                                      attributes: [.font: NSFont.systemFont(ofSize: 14)])
        return try? text.data(from: NSRange(location: 0, length: text.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    }

    private static func pdf() -> Data? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return nil }
        for page in 1...3 {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("Forecast, page \(page)" as NSString).draw(at: CGPoint(x: 60, y: 760),
                                                        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 24),
                                                                         .foregroundColor: NSColor.black])
            for line in 0..<24 {
                ("Line \(line + 1): demand grows by \(line % 7 + 2) percent in the next quarter." as NSString)
                    .draw(at: CGPoint(x: 60, y: 720 - CGFloat(line) * 24),
                          withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
#endif

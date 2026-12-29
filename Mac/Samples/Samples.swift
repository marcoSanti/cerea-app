#if DEBUG
import AppKit
import Foundation

/// Made-up data that fills every screen, hard cases included.
enum Samples {
    static let account = AccountState(name: "ada.lovelace", server: "chat.example.org", email: "ada@example.org")

    static let projects = [
        ProjectState(id: "p-launch", name: "Q4 launch"),
        ProjectState(id: "p-infra", name: "Infrastructure and on-call handbook"),
    ]

    static func ago(_ hours: Double) -> Date { Date().addingTimeInterval(-hours * 3600) }

    static var chats: [ChatRowState] {
        [
            row("markdown", "Quota policy recommendation", 0.1),
            row("approval", "Start an agent on my computer to run the tests", 0.2, mark: .waiting),
            row("streaming", "Draft the Q4 launch announcement", 0.3, mark: .live),
            row("long-title", "A very long chat title that goes on and on about the retry policy, the backoff schedule, the queue depth and everything else we discussed on Tuesday", 0.5),
            row("code", "Rename photos with a Python script", 1),
            row("table", "Compare the pricing tiers", 2),
            row("rtl", "ترجمة إعلان الإطلاق", 3),
            row("failed", "Summarise the vendor contract", 4),
            row("agents", "Research: SQLite or Postgres for small teams", 26),
            row("question", "Plan the team offsite", 28),
            row("browser", "Book the meeting room", 30),
            row("schedule", "Weekly status email", 75, unread: true),
            row("long", "Incident review: the slow dashboard", 100),
            row("artifacts", "Launch material", 24 * 11),
            row("old-1", "Onboarding checklist for new hires", 24 * 12),
            row("old-2", "Names for the usage dashboard", 24 * 20),
            row("old-3", "Regex to validate invoice numbers", 24 * 50),
            row("old-4", "Trip itinerary for Turin", 24 * 80),
            row("launch-1", "Release notes outline", 5, project: "p-launch"),
            row("launch-2", "Press list", 50, project: "p-launch"),
            row("infra-1", "Explain our retry policy", 90, project: "p-infra"),
        ]
    }

    private static func row(_ id: String, _ title: String, _ hours: Double, mark: ChatRowState.Mark = .none,
                            project: String? = nil, unread: Bool = false) -> ChatRowState {
        ChatRowState(id: id, title: title, projectID: project, updated: ago(hours), mark: mark, unread: unread)
    }

    static let starters = [
        StarterState(id: "doc", title: "Draft a document", symbol: "doc.text", prompt: "Draft a short document about "),
        StarterState(id: "file", title: "Analyse a file", symbol: "doc.text.magnifyingglass", prompt: "Analyse the attached file and "),
        StarterState(id: "plan", title: "Plan something", symbol: "checklist", prompt: "Help me plan "),
        StarterState(id: "about", title: "Ask about Cerea", symbol: "sparkles", prompt: "What can you do in Cerea, and what should I try first?", send: true),
    ]

    static var composer: ComposerState {
        ComposerState(
            models: [
                ModelState(id: "oss", name: "GPT-OSS 120B", efforts: ["low", "medium", "high"]),
                ModelState(id: "qwen", name: "Qwen 3 Coder", efforts: ["off", "low", "high", "xhigh"]),
                ModelState(id: "small", name: "Mistral Small"),
                ModelState(id: "custom:menu", name: "Menu helper", detail: "Plans the week's lunches", base: "GPT-OSS 120B"),
                ModelState(id: "my/gpt", name: "GPT (mine)", ownKey: true, images: true),
            ],
            modelID: "oss", effort: "medium",
            connectors: [
                ConnectorState(id: "web", name: "Web search", on: true),
                ConnectorState(id: "git", name: "GitLab", on: true),
                ConnectorState(id: "cal", name: "Calendar", on: false, needsSignIn: true),
            ]
        )
    }

    static var attachments: [AttachmentState] {
        [
            AttachmentState(id: "a1", name: "vendor-contract-final-v3-signed-both-parties.pdf", detail: "PDF · 1.2 MB"),
            AttachmentState(id: "a2", name: "whiteboard.png", detail: "Image · 640 KB", thumbnail: picture(.systemTeal, .systemIndigo)),
            AttachmentState(id: "a3", name: "recording.mov", detail: "", failed: "This kind of file can't be attached"),
        ]
    }

    /// A picture drawn here, so samples need no image files.
    static func picture(_ a: NSColor, _ b: NSColor, width: Int = 480, height: Int = 320) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: a, ending: b)?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 35)
        NSColor.white.withAlphaComponent(0.85).setFill()
        for i in 0..<5 {
            NSBezierPath(roundedRect: NSRect(x: 40 + i * 82, y: 50, width: 54, height: 50 + (i * 47) % 170),
                         xRadius: 6, yRadius: 6).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// A made-up web page, for the browser approval.
    static func pagePicture() -> Data? {
        let size = NSSize(width: 520, height: 260)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor(white: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 520, height: 36).fill()
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 17), .foregroundColor: NSColor.black]
            let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray]
            "rooms.example.org".draw(at: NSPoint(x: 16, y: 11), withAttributes: body)
            "Book Sala Po".draw(at: NSPoint(x: 24, y: 60), withAttributes: title)
            "Thursday, 14:00 to 15:00 · 8 seats".draw(at: NSPoint(x: 24, y: 90), withAttributes: body)
            for y in [124, 160] {
                NSColor(white: 0.8, alpha: 1).setStroke()
                NSBezierPath(roundedRect: NSRect(x: 24, y: y, width: 300, height: 26), xRadius: 5, yRadius: 5).stroke()
            }
            NSColor.systemBlue.setFill()
            NSBezierPath(roundedRect: NSRect(x: 24, y: 206, width: 120, height: 30), xRadius: 6, yRadius: 6).fill()
            "Confirm".draw(at: NSPoint(x: 60, y: 213), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.white])
            return true
        }
        guard let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }
}
#endif

import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// What the tools' pages share: the words above, a field, the empty state of a tool that is not set
/// up, and copying.

struct ToolIntro: View {
    let text: String
    var limits: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: text).textFont(13).foregroundStyle(Color.inkMuted)
            if !limits.isEmpty { Text(verbatim: limits).textFont(11).foregroundStyle(Color.inkFaint) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ToolUnavailable: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Text(verbatim: title).textFont(14, .semibold)
            Text(verbatim: detail).textFont(12).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 380)
        .frame(maxWidth: .infinity)
        .padding(32)
        .accessibilityElement(children: .combine)
    }
}

/// Where the one file of a tool is put: dropped on it or picked.
struct ToolFileZone: View {
    let title: String
    let types: [UTType]
    let choose: (URL) -> Void
    @State private var over = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.and.arrow.down").font(.system(size: 18)).foregroundStyle(Color.inkFaint)
                .accessibilityHidden(true)
            Text(verbatim: title).textFont(13).foregroundStyle(Color.inkMuted)
            Button(L("Choose a File…")) { pick() }.buttonStyle(AppButtonStyle())
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(over ? Color.sunken : Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            .strokeBorder(over ? Color.brand : Color.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            guard let file = urls.first(where: \.isFileURL) else { return false }
            choose(file)
            return true
        } isTargeted: { over = $0 }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if !types.isEmpty { panel.allowedContentTypes = types }
        panel.begin { answer in
            guard answer == .OK, let url = panel.url else { return }
            Task { @MainActor in choose(url) }
        }
    }
}

@MainActor
enum ToolClipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// "3:07" or "1:02:05".
func toolDuration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}

/// A time of the server, in the user's own words.
func toolWhen(_ text: String?) -> String {
    guard let text, let date = parseDate(text) else { return "" }
    return date.formatted(date: .abbreviated, time: .shortened)
}

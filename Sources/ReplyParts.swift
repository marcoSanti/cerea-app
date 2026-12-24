import CereaCore
import SwiftUI

struct ThinkBubble: View {
    let text: String
    let open: Bool       // still being written
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(open ? "Thinking…" : "Thought process").font(.system(size: 14))
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(expanded || open ? 90 : 0))
                }
                .foregroundStyle(Color.inkMuted).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if (expanded || open) && !text.isEmpty {
                Text(text).font(.system(size: 14)).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 2) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The assistant's side of the conversation: thinking in its own bubble, the answer in another.
struct ReplyBubbles: View {
    let content: String
    var reasoning: String = ""
    var streaming = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !reasoning.isEmpty { ThinkBubble(text: reasoning, open: streaming && content.isEmpty) }
            ForEach(ReplyParts.split(content)) { p in
                switch p.kind {
                case .think(let open): ThinkBubble(text: p.text, open: open && streaming)
                case .answer:
                    MarkdownView(text: p.text).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

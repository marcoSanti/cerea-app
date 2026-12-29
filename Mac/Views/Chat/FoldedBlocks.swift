import CereaCore
import SwiftUI

/// A finished reply's runs of thinking and tool rows fold into one line, "Used 6 tools".
enum FoldedBlocks {
    struct Item: Identifiable {
        enum Kind {
            case summary(tools: Int)
            /// `fold`: the run it belongs to, shown only while that is open.
            case block(BlockState, fold: String?)
        }
        var id: String
        var kind: Kind
    }

    static func of(_ blocks: [(key: String, block: BlockState)], streaming: Bool) -> [Item] {
        var items = blocks.map { Item(id: $0.key, kind: .block($0.block, fold: nil)) }
        guard !streaming else { return items }
        // A tool's page is never folded away, and does not end the run of rows it stands in.
        let rows = blocks.indices.filter { if case .app = blocks[$0].block { false } else { true } }
        let foldable = rows.map { index in
            switch blocks[index].block {
            case .reasoning: true
            case .tool(let tool): tool.state != .waiting
            default: false
            }
        }
        for run in ToolRuns.runs(foldable).reversed() {
            let first = rows[run.lowerBound]
            let fold = "run/" + blocks[first].key
            var tools = 0
            for position in run {
                let index = rows[position]
                if case .tool = blocks[index].block { tools += 1 }
                items[index] = Item(id: blocks[index].key, kind: .block(blocks[index].block, fold: fold))
            }
            items.insert(Item(id: fold, kind: .summary(tools: tools)), at: first)
        }
        return items
    }
}

struct RunSummary: View {
    let tools: Int
    let place: String
    @Environment(MacStore.self) private var store: MacStore?

    private var open: Bool { store?.folds[place, otherwise: false] ?? false }

    var body: some View {
        Button { store?.folds[place, otherwise: false] = !open } label: {
            HStack(spacing: 6) {
                Text(tools == 0 ? L("Thought") : tools == 1 ? L("Used 1 tool") : L("Used \(tools) tools")).textFont(12)
                Image(systemName: "chevron.right").textFont(9, .semibold).rotationEffect(.degrees(open ? 90 : 0))
            }
            .foregroundStyle(Color.inkMuted)
            .padding(.vertical, 2).padding(.horizontal, 6)
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.leading, -6)
        .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
    }
}

/// A block of a run, shown while the run is open.
struct FoldedBlock<Content: View>: View {
    let place: String?
    @ViewBuilder let content: Content
    @Environment(MacStore.self) private var store: MacStore?

    var body: some View {
        if place.map({ store?.folds[$0, otherwise: false] ?? false }) ?? true { content }
    }
}

import CereaCore
import SwiftUI

/// Resources, as in the web interface: one page with its kinds side by side.
struct ResourcesPage: View {
    @Bindable var store: MacStore
    let context: PageContext
    let kind: ResourcePage

    var body: some View {
        PageFrame(title: L("Resources"), width: Metrics.settingsPage) {
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                picker
                Group {
                    switch kind {
                    case .knowledge: KnowledgePageView(store: store, context: context)
                    case .memory: MemoryPageView(store: store, context: context)
                    case .skills: SkillsPageView(store: store, context: context)
                    case .models: ModelsPageView(store: store, context: context)
                    case .connectors: ConnectorsPageView(store: store, context: context)
                    case .agents: AgentsPageView(store: store, context: context)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    /// Side by side where there is room, a menu where there is not.
    private var picker: some View {
        ViewThatFits(in: .horizontal) {
            kinds.pickerStyle(.segmented).fixedSize()
            kinds.pickerStyle(.menu).fixedSize()
        }
    }

    private var kinds: some View {
        Picker(L("Kind of resource"), selection: Binding(get: { kind }, set: { store.page = .resources($0) })) {
            ForEach(ResourcePage.allCases.filter { store.can(.resources($0)) }, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }
}

extension ResourcePage {
    var title: String {
        switch self {
        case .knowledge: L("Knowledge")
        case .memory: L("Memory")
        case .skills: L("Skills")
        case .models: L("Models")
        case .connectors: L("Connectors")
        case .agents: L("Agents")
        }
    }
}

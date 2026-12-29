import CereaCore
import SwiftUI

/// The page the window shows instead of a chat. Each page is a view of its own in this folder, over a
/// model in `Core/Sources/CereaCore/Pages`, which is tested on Linux.
struct PageHost: View {
    let store: MacStore
    let page: AppPage
    let context: PageContext

    var body: some View {
        Group {
            switch page {
            case .chats: ChatsPage(store: store, context: context)
            case .projects: ProjectsPage(store: store, context: context)
            case .agentsStart: ComputersPage(store: store, context: context)
            case .project(let id): ProjectPage(store: store, context: context, id: id)
            case .folder(let computer, let folder):
                FolderPage(store: store, context: context, computer: computer, folderID: folder)
            case .tools(let tool): ToolsPage(store: store, context: context, tool: tool)
            case .resources(let kind): ResourcesPage(store: store, context: context, kind: kind)
            }
        }
        // A page, or another project or account, starts anew.
        .id(page)
        .id(ObjectIdentifier(context))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
    }
}

/// The rows above the chats that open pages.
struct PageRows: View {
    let store: MacStore

    var body: some View {
        if store.can(.chats) { row(L("All Chats"), "tray.full", .chats) { $0 == .chats } }
        if let first = ToolPage.allCases.first(where: { store.can(.tools($0)) }) {
            row(L("Tools"), "wrench.and.screwdriver", .tools(first)) { if case .tools = $0 { true } else { false } }
                .overlay(alignment: .trailing) { SidebarScheduleCount(store: store) }
        }
        if let first = ResourcePage.allCases.first(where: { store.can(.resources($0)) }) {
            row(L("Resources"), "books.vertical", .resources(first)) { if case .resources = $0 { true } else { false } }
        }
    }

    private func row(_ title: String, _ symbol: String, _ page: AppPage, selected: (AppPage) -> Bool) -> some View {
        Button { store.page = page } label: {
            Label(title, systemImage: symbol).textFont(13).lineLimit(1).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle(selected: store.page.map(selected) ?? false))
        .accessibilityAddTraits(store.page.map(selected) == true ? .isSelected : [])
    }
}

/// A page's title with what it offers on the right, and its sections under it when it has several.
struct PageFrame<Actions: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    /// The widest the content gets; pages of one kind share it.
    var width: CGFloat = 872
    /// Puts the actions under the title where the window has no room for both.
    var stacksActions = false
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 14)
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 24).padding(.top, 18)
        .frame(maxWidth: width + 48, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var header: some View {
        if stacksActions {
            ViewThatFits(in: .horizontal) {
                beside
                VStack(alignment: .leading, spacing: 10) {
                    titles
                    actions()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            beside
        }
    }

    private var beside: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            titles
            Spacer(minLength: 12)
            actions()
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).textFont(20, .semibold).lineLimit(2).accessibilityAddTraits(.isHeader)
                // Measured whole, so that it is never squeezed to a letter a line beside wide actions.
                .fixedSize(horizontal: stacksActions, vertical: false)
            if let subtitle { Text(verbatim: subtitle).textFont(12).foregroundStyle(Color.inkMuted) }
        }
    }
}

/// A list that is loading, empty or not to be had; `content` when there is something to show.
struct ListStates<Content: View>: View {
    /// The pages' phase: the sidebar has one of its own by the same name.
    let phase: CereaCore.ListPhase
    let empty: Bool
    /// What an empty list says.
    let nothing: String
    let retry: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        switch phase {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let problem):
            VStack(spacing: 10) {
                Text(verbatim: LiveMapping.words(problem)).textFont(13).foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                Button(L("Try Again"), action: retry)
            }
            .frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded where empty:
            Text(verbatim: nothing).textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                .frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded: content()
        }
    }
}

import CereaCore
import SwiftUI

/// The session whose transcript a view is in; nil in a chat.
struct AgentContext: Equatable {
    var ref: AgentRef
    var place: AgentPlace
}

extension EnvironmentValues {
    @Entry var agentContext: AgentContext? = nil
}

/// A mark of a session: what it needs, or what became of it. With its words where there is room.
struct SessionMarkView: View {
    let mark: AgentRow.Mark
    var words = false

    var body: some View {
        if mark != .none {
            HStack(spacing: 4) {
                switch mark {
                case .none: EmptyView()
                case .working: LiveDot()
                case .needsYou: Image(systemName: "hand.raised.fill").textFont(10).foregroundStyle(Color.warn)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").textFont(10).foregroundStyle(Color.danger)
                }
                if words {
                    Text(sessionMarkWord(mark)).textFont(11, .medium).fixedSize()
                        .foregroundStyle(mark == .needsYou ? Color.warn : mark == .failed ? .danger : .inkMuted)
                }
            }
            .help(sessionMarkWord(mark))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sessionMarkWord(mark))
        }
    }
}

func sessionMarkWord(_ mark: AgentRow.Mark) -> String {
    switch mark {
    case .none: ""
    case .working: L("Working")
    case .needsYou: L("Needs you")
    case .failed: L("Failed")
    }
}

/// The word for a computer that is not simply there.
func computerStatusWord(_ status: AgentComputer.Status) -> String {
    switch status {
    case .online: L("Online")
    case .offline: L("Offline")
    case .unconfirmed: L("Not confirmed")
    case .expired: L("Expired")
    }
}

func permissionName(_ permissions: AgentPermissions) -> String {
    switch permissions {
    case .plan: L("Plan")
    case .ask: L("Ask")
    case .auto: L("Auto")
    case .allow: L("Allow")
    }
}

/// One line each, as the web's page on permissions has it.
func permissionHelp(_ permissions: AgentPermissions) -> String {
    switch permissions {
    case .plan: L("Reads and plans. Anything that would change something is refused.")
    case .ask: L("Actions ask you first. Reading inside the folder doesn't.")
    case .auto: L("Each kind of action runs, is checked by your reviewer or comes to you, as you set it on the web.")
    case .allow: L("Never asks. Everything runs, apart from a few limits that always hold.")
    }
}

/// Shown where agents can't be, until the user signs in again.
struct AgentsSignInCard: View {
    let store: MacStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("Sign in again"), systemImage: "lock").textFont(13, .semibold)
            Text(L("Computers and agent sessions need a sign-in from the last 7 days. Your chats keep working, and so do your computers."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            Button(L("Sign In Again")) { store.actions.signInAgain() }.buttonStyle(AppButtonStyle(kind: .primary))
                .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
    }
}

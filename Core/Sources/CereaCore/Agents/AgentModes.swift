#if os(macOS) || os(Linux)
/// Which of an engine's modes stand beside the permissions of a session, as on the web (`engineModes.ts`,
/// `AgentComposer.svelte`). The permissions run `plan` for Plan and `build` otherwise, so those two are not
/// offered. Only opencode has agents of the user's own; another engine's modes are its own permission
/// setting, offered only to leave one that is not the usual.
public enum AgentModes {
    static let driven = ["build", "plan"]

    /// What the menu lists: nothing, and there is no menu.
    public static func offered(_ modes: [AgentChoice], current: String?, engine: String,
                               permissions: AgentPermissions?, subagent: Bool) -> [AgentChoice] {
        guard let permissions, !subagent else { return modes.count > 1 ? modes : [] }
        if let usual = usual(engine), !isUnusual(current, usual: usual, modes) { return [] }
        let own = modes.filter { !driven.contains($0.id) }
        guard let current, !driven.contains(current) else { return own }
        // The permissions never switch away from an agent the user picked: the menu is the way back.
        // The web has none here.
        let back = driven(by: permissions, of: modes)
        return modes.filter { $0.id == back } + own
    }

    /// The mode that goes with these permissions, when the engine has it.
    static func driven(by permissions: AgentPermissions, of modes: [AgentChoice]) -> String? {
        let wanted = permissions == .plan ? "plan" : "build"
        return modes.contains { $0.id == wanted } ? wanted : nil
    }

    /// What a new session can start in: the mode of its permissions stands for itself, so it is no choice alone.
    public static func toStart(_ modes: [AgentChoice], permissions: AgentPermissions,
                               current: String?) -> [AgentChoice] {
        let own = driven(by: permissions, of: modes)
        let out = modes.filter { $0.id == own || $0.id == current || !driven.contains($0.id) }
        return out.count > 1 ? out : []
    }

    /// The mode to switch to after the permissions were set; nil in one that the user picked. Also asked for when
    /// the session is said to be in it: that may be what an earlier read said.
    static func toFollow(_ permissions: AgentPermissions, current: String?, of modes: [AgentChoice]) -> String? {
        current.map(driven.contains) ?? true ? driven(by: permissions, of: modes) : nil
    }

    /// The mode a session of another engine normally is in; nil for opencode, and for an engine that is not known.
    private static func usual(_ engine: String) -> String? {
        let name = (engine.hasPrefix("acp:") ? String(engine.dropFirst(4)) : engine).lowercased()
        return switch name {
        case "", "opencode": nil
        case "vibe", "mistral-vibe", "@mistralai/mistral-vibe": "ask"
        case "goose": "approve"
        default: "default"
        }
    }

    /// `plan` is the permissions' own, unless the engine lists one, which only the menu leaves.
    private static func isUnusual(_ mode: String?, usual: String, _ modes: [AgentChoice]) -> Bool {
        guard let mode, !mode.isEmpty, mode != "build", mode != usual else { return false }
        return mode != "plan" || modes.contains { $0.id == "plan" }
    }
}
#endif

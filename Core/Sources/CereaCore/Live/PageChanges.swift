#if os(macOS) || os(Linux)
import Foundation

/// What a page changed that the chats show too.
extension ChatEngine {
    func adopt(_ settings: Settings) {
        guard let account else { return }
        account.settings = settings
        account.settingsSaves += 1
        if settings.locationMode != "device" { env.forgetLocation() }
        changed()
    }

    func rereadChoices() {
        guard let account else { return }
        Task { await account.readChoices() }
    }

    func forgetAllChats() {
        guard let account else { return }
        for chat in account.chats.values { chat.cancel() }
        account.gone.formUnion(account.chats.keys)
        account.chats = [:]
        account.openID = nil
        account.rows = []
        account.searchResults = nil
        account.approvals = []
        changed()
        account.refreshList()
    }
}
#endif

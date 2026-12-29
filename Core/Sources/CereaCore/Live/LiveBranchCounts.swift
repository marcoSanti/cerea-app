#if os(macOS) || os(Linux)
extension Account {
    /// Asks the server once whether it counts an artifact's versions on a branch. Only a chat whose
    /// branches hold the same artifact needs to know.
    func readCountsByBranch() {
        // Servers below revision 5 never do.
        guard countsByBranch == nil, !askingCountsByBranch, countsByBranchFailures < 3, pages.revision >= 5 else { return }
        askingCountsByBranch = true
        Task { [weak self] in
            guard let self else { return }
            let result = await attempt({ try await self.client.countsVersionsByBranch() })
            askingCountsByBranch = false
            switch result {
            case .success(let does):
                countsByBranch = does
                if does { changed() }
            case .failure: countsByBranchFailures += 1
            case nil: break
            }
        }
    }
}
#endif

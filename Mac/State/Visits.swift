import CereaCore
import Foundation

/// What the window can show: Back and Forward go through them.
enum VisitedPlace: Equatable {
    /// nil is a new chat.
    case chat(String?)
    case session(AgentRef)
    case page(AppPage)
}

extension MacStore {
    /// What the window shows now.
    private var shownPlace: VisitedPlace {
        if let page { return .page(page) }
        if let open = openHead { return .session(open.ref) }
        return .chat(selection)
    }

    var canGoBack: Bool { visits.canGoBack(from: shownPlace) }
    var canGoForward: Bool { visits.canGoForward(from: shownPlace) }

    /// Said before the window goes to `place`.
    func goes(to place: VisitedPlace) {
        guard !retracing else { return }
        visits.visit(place, from: shownPlace)
    }

    func goBack() { retrace { $0.goBack() } step: { $0.goBack(from: $1) } }
    func goForward() { retrace { $0.goForward() } step: { $0.goForward(from: $1) } }

    private func retrace(_ again: @escaping (MacStore) -> Void,
                         step: (inout VisitHistory<VisitedPlace>, VisitedPlace) -> VisitedPlace?) {
        if !mayLeaveFile({ [weak self] in if let self { again(self) } }) { return }
        guard let place = step(&visits, shownPlace) else { return }
        retracing = true
        defer { retracing = false }
        switch place {
        case .chat(let id): select(id)
        case .session(let ref): openSession(ref)
        case .page(let page): self.page = page
        }
    }
}

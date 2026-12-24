import CereaCore
import SwiftUI

private struct FoldPlaceKey: EnvironmentKey { static let defaultValue = "" }

extension EnvironmentValues {
    /// Where in the transcript a view is, so that a fold there is found again.
    var foldPlace: String {
        get { self[FoldPlaceKey.self] }
        set { self[FoldPlaceKey.self] = newValue }
    }
}

extension View {
    func foldPlace(_ part: String) -> some View { transformEnvironment(\.foldPlace) { $0 += "/" + part } }
}

/// Open or closed, as the user left it: kept in the store, not by the row.
struct Fold: DynamicProperty {
    @Environment(MacStore.self) private var store: MacStore?
    @Environment(\.foldPlace) private var place
    private let name: String

    init(_ name: String) { self.name = name }

    func isOpen(_ startsOpen: Bool = false) -> Bool {
        store?.folds[place + "/" + name, otherwise: startsOpen] ?? startsOpen
    }

    func set(_ open: Bool) { store?.folds[place + "/" + name, otherwise: false] = open }
}

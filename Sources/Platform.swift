import SwiftUI
import UIKit
typealias PlatformImage = UIImage

// Small helpers over UIKit and SwiftUI that the views share.

/// Printed in debug builds only. Pass addresses and errors through `loggable`.
func debugLog(_ text: @autoclosure () -> String) {
    #if DEBUG
    print(text())
    #endif
}

@MainActor
func openOutside(_ url: URL) {
    UIApplication.shared.open(url)
}

@MainActor
func copyText(_ text: String) {
    UIPasteboard.general.string = text
}

extension Image {
    init(platformImage: PlatformImage) {
        self.init(uiImage: platformImage)
    }
}

extension ToolbarItemPlacement {
    static var barTrailing: ToolbarItemPlacement {
        .topBarTrailing
    }
    /// The button that closes a sheet without keeping anything.
    static var sheetCancel: ToolbarItemPlacement {
        .topBarTrailing
    }
    static var sheetDone: ToolbarItemPlacement {
        .topBarTrailing
    }
}

extension View {
    func inlineTitle() -> some View {
        navigationBarTitleDisplayMode(.inline)
    }

    func hiddenNavigationBar() -> some View {
        toolbar(.hidden, for: .navigationBar)
    }

    func dismissesKeyboardOnScroll() -> some View {
        scrollDismissesKeyboard(.interactively)
    }

    func addressEntry() -> some View {
        textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
    }

    func compactSections() -> some View {
        listSectionSpacing(.compact)
    }
}

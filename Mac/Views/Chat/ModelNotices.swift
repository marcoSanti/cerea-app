import SwiftUI

/// Above the message box: there is no model at all, or this chat's model was removed.
struct ModelNotices: View {
    @Bindable var store: MacStore
    /// Chats whose notice was dismissed.
    @AppStorage("chat.modelGoneSeen", store: AppDefaults.current) private var seen = ""

    private var chat: String { store.selection ?? "" }
    private var dismissed: Bool { seen.split(separator: "\n").contains { $0 == chat } }

    var body: some View {
        if store.composer.noModels {
            notice(L("No models are available yet. Ask your administrator to set one up."))
        } else if store.composer.modelGone && !dismissed {
            notice(L("This chat's model is no longer available. Choose another to go on.")) {
                Button(L("Dismiss"), systemImage: "xmark") {
                    seen = (seen.split(separator: "\n").suffix(199).map(String.init) + [chat]).joined(separator: "\n")
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.inkFaint)
                .help(L("Dismiss"))
            }
        }
    }

    private func notice(_ text: String, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.warn).accessibilityHidden(true)
            Text(text).textFont(12).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.warnSubtle, in: RoundedRectangle(cornerRadius: Radius.md))
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
    }
}

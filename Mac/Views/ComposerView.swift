import SwiftUI

struct ComposerView: View {
    @Bindable var store: MacStore
    @State private var height: CGFloat = 20
    @Environment(\.textScale) private var scale

    private var text: Binding<String> {
        Binding(get: { store.drafts[store.selection] }, set: { store.drafts[store.selection] = $0 })
    }

    private var state: ComposerState { store.composer }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.attachments.isEmpty {
                Flow(spacing: 8) {
                    ForEach(state.attachments) { a in
                        FileChip(name: a.name, detail: a.detail, thumbnail: a.thumbnail, problem: a.failed,
                                 remove: { store.actions.removeAttachment(a.id) }, key: a.id)
                    }
                }
            }
            ZStack(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(L("Ask anything")).textFont(14).foregroundStyle(Color.inkFaint)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                ComposerTextView(text: text, height: $height, fontSize: (14 * scale).rounded(),
                                 chat: store.selection ?? "", focus: store.focusComposer, served: store.servedComposerFocus,
                                 store: store,
                                 onFocus: { store.servedComposerFocus = $0 },
                                 onSend: { store.send() }, onFiles: { store.attach($0) },
                                 onPicture: { store.actions.attachData($0, $1) })
                    .frame(height: min(max(height, 17 * scale), 180))
            }
            .padding(.horizontal, 4)
            HStack(spacing: 4) {
                IconButton(symbol: "plus", label: L("Attach files (⌘O)"), size: 14) { pickFiles(store) }
                if !state.models.isEmpty { modelMenu }
                if !state.connectors.isEmpty { connectorMenu }
                Spacer(minLength: 8)
                sendButton
            }
        }
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 9)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.composer, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.composer, style: .continuous).strokeBorder(Color.line))
        .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
    }

    private var sendButton: some View {
        let stop = state.streaming
        let enabled = stop || store.canSend
        return Button { if stop { store.actions.stop() } else { store.send() } } label: {
            Image(systemName: stop ? "stop.fill" : "arrow.up")
                .font(.system(size: stop ? 11 : 14, weight: .bold))
                .foregroundStyle(enabled ? Color.white : Color.inkFaint)
                .frame(width: 30, height: 30)
                .background(enabled ? Color.brandSolid : Color.hoverFill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(stop ? L("Stop (⌘.)") : L("Send (Return)"))
        .accessibilityLabel(stop ? L("Stop") : L("Send"))
    }

    private var modelMenu: some View {
        Menu {
            Picker(L("Model"), selection: Binding(get: { state.modelID ?? "" }, set: { store.actions.selectModel($0) })) {
                ForEach(state.models) { m in Text(verbatim: m.name).tag(m.id) }
            }
            .pickerStyle(.inline)
            if let efforts = state.model?.efforts, !efforts.isEmpty {
                Picker(L("Effort"), selection: Binding(get: { state.effort ?? "" }, set: { store.actions.selectEffort($0) })) {
                    ForEach(efforts, id: \.self) { e in Text(effortName(e)).tag(e) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: state.model?.name ?? L("Model")).textFont(12, .medium).lineLimit(1)
                if let effort = state.effort, state.model?.efforts.isEmpty == false {
                    Text(effortName(effort)).textFont(12).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                Image(systemName: "chevron.down").textFont(8, .semibold)
            }
            .padding(.horizontal, 8).frame(height: 26)
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(L("Model: \(state.model?.name ?? "")"))
    }

    private var connectorMenu: some View {
        let on = state.connectors.filter(\.on).count
        return Menu {
            ForEach(state.connectors) { c in
                Toggle(c.needsSignIn ? L("\(c.name) (sign-in needed)") : c.name,
                       isOn: Binding(get: { c.on }, set: { _ in store.actions.toggleConnector(c.id) }))
                    .disabled(c.locked)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "puzzlepiece.extension").textFont(13)
                if on > 0 { Text(verbatim: "\(on)").textFont(11, .medium).monospacedDigit() }
            }
            .padding(.horizontal, 7).frame(height: 26)
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help(L("Connectors"))
        .accessibilityLabel(L("Connectors, \(on) on"))
    }
}

/// The server's effort levels in words; an unknown one is shown as it is.
func effortName(_ level: String) -> String {
    switch level {
    case "off": L("Off")
    case "minimal": L("Minimal")
    case "low": L("Low")
    case "medium": L("Medium")
    case "high": L("High")
    case "xhigh": L("Extra high")
    case "max": L("Max")
    default: level
    }
}

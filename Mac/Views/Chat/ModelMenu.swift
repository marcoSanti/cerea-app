import CereaCore
import SwiftUI

/// The model and effort button of a message box, as in the web interface: the chosen and recent
/// models with their descriptions, a search over all of them when there are many, and the effort.
struct ModelMenu: View {
    let models: [ModelState]
    let id: String?
    let effort: String?
    /// The narrow panel has no room for the name.
    let compact: Bool
    /// The agent sessions' picks are remembered apart from the chats'.
    var session = false
    let select: (String) -> Void
    let selectEffort: (String?) -> Void
    /// Nil where the level cannot go back to the default; else whether one is chosen.
    var chosen: Bool? = nil

    @State private var open = false
    @State private var searching = false
    /// The row the arrows are on.
    @State private var active: String? = nil
    @FocusState private var focused: Bool
    @AppStorage("chat.recentModels", store: AppDefaults.current) private var chatRecent = ""
    @AppStorage("code.recentModels", store: AppDefaults.current) private var codeRecent = ""
    @Environment(\.textScale) private var scale

    private var model: ModelState? { models.first { $0.id == id } }
    private var recent: [String] { (session ? codeRecent : chatRecent).split(separator: "\n").map(String.init) }
    private var short: [ModelState] {
        let byID = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ModelPicking.shortList(models.map(\.id), current: id, recent: recent).compactMap { byID[$0] }
    }

    var body: some View {
        Button {
            searching = false
            active = id
            open = true
        } label: {
            HStack(spacing: 4) {
                if compact {
                    Image(systemName: "cpu").textFont(12)
                } else {
                    Text(verbatim: model?.name ?? L("Model")).textFont(12, .medium).lineLimit(1)
                    if let effort, model?.efforts.isEmpty == false {
                        Text(effortName(effort)).textFont(12).foregroundStyle(Color.inkFaint).lineLimit(1)
                    }
                }
                Image(systemName: "chevron.down").textFont(8, .semibold)
            }
            .padding(.horizontal, 8).frame(height: 26)
        }
        .buttonStyle(QuietButtonStyle())
        .fixedSize()
        .help(model?.name ?? L("Model"))
        .accessibilityLabel(L("Model: \(model?.name ?? "")"))
        .popover(isPresented: $open, arrowEdge: .top) {
            if searching { all } else { menu }
        }
    }

    // MARK: The first list

    private var menu: some View {
        VStack(alignment: .leading, spacing: 1) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(short) { m in row(m).id(m.id) }
                    }
                }
                .frame(maxHeight: (320 * scale).rounded())
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: active) { _, to in if let to { proxy.scrollTo(to) } }
            }
            if models.isEmpty {
                Text(L("No model matches.")).textFont(12).foregroundStyle(Color.inkFaint).padding(8)
            }
            if let efforts = model?.efforts, !efforts.isEmpty {
                Divider().padding(.vertical, 4)
                Picker(L("Effort"), selection: Binding(get: { chosen == false ? "" : effort ?? "" },
                                                       set: { selectEffort($0) })) {
                    if chosen != nil { Text(L("Default")).tag("") }
                    ForEach(efforts, id: \.self) { e in Text(effortName(e)).tag(e) }
                }
                .pickerStyle(.menu).textFont(12)
                .padding(.horizontal, 8)
            }
            if !ModelPicking.listsEvery(models.map(\.id)) {
                Divider().padding(.vertical, 4)
                Button { searching = true } label: {
                    HStack {
                        Text(L("More Models…")).textFont(13)
                        Spacer()
                        Image(systemName: "chevron.right").textFont(9, .semibold)
                    }
                    .padding(.horizontal, 8).frame(minHeight: 28)
                }
                .buttonStyle(RowButtonStyle(selected: false))
            }
        }
        .padding(6)
        .frame(width: (320 * scale).rounded())
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) {
            if let active, short.contains(where: { $0.id == active }) { pick(active) }
            return .handled
        }
        .onExitCommand { open = false }
    }

    private func move(_ by: Int) {
        active = QuickSearch.step(active, by: by, in: short.map(\.id))
    }

    private func row(_ m: ModelState) -> some View {
        Button { pick(m.id) } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: m.name).textFont(13).lineLimit(1).truncationMode(.tail)
                        if let base = m.base {
                            Text(verbatim: "· " + base).textFont(12).foregroundStyle(Color.inkFaint).lineLimit(1)
                        }
                        ForEach(marks(m), id: \.self) { RowMark(text: $0) }
                    }
                    if !m.detail.isEmpty {
                        Text(verbatim: m.detail).textFont(11).foregroundStyle(Color.inkFaint)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 4)
                abilities(m)
                Image(systemName: "checkmark").textFont(11, .semibold).opacity(m.id == id ? 1 : 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(active == m.id ? Color.selectedFill : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        }
        .buttonStyle(RowButtonStyle(selected: false))
        .help(help(m))
        .accessibilityLabel(help(m))
        .accessibilityAddTraits(m.id == id ? [.isSelected] : [])
    }

    private func marks(_ m: ModelState) -> [String] {
        (m.base != nil ? [L("custom")] : []) + (m.ownKey ? [L("Your key")] : [])
    }

    private func abilities(_ m: ModelState) -> some View {
        HStack(spacing: 3) {
            if m.images { Image(systemName: "photo").help(L("Reads pictures")) }
            if m.tools { Image(systemName: "wrench").help(L("Uses tools")) }
            if !m.efforts.isEmpty { Image(systemName: "brain").help(L("Thinks before it answers")) }
        }
        .textFont(9).foregroundStyle(Color.inkFaint)
        .accessibilityHidden(true)
    }

    /// Everything a row says, in words.
    private func help(_ m: ModelState) -> String {
        var parts = [m.name]
        if let base = m.base { parts.append(L("custom, on \(base)")) }
        if m.ownKey { parts.append(L("Uses your own API key")) }
        if !m.detail.isEmpty { parts.append(m.detail) }
        if m.images { parts.append(L("Reads pictures")) }
        if m.tools { parts.append(L("Uses tools")) }
        if !m.efforts.isEmpty { parts.append(L("Thinks before it answers")) }
        return parts.joined(separator: ". ")
    }

    // MARK: All of them

    private var all: some View {
        SearchChooser(placeholder: L("Search models"), nothing: L("No model matches that search."), rows: { query in
            let found = models.filter { m in
                ModelPicking.matches(query, in: [m.id, m.name, m.base ?? "", m.detail])
            }
            return (found.filter { $0.id == id } + found.filter { $0.id != id }).map { m in
                ChooserRow(id: m.id, title: m.base.map { "\(m.name) · \($0)" } ?? m.name, checked: m.id == id,
                           note: m.detail, marks: marks(m))
            }
        }, choose: { pick($0.id) }, cancel: { searching = false })
    }

    private func pick(_ picked: String) {
        open = false
        guard picked != id else { return }
        let next = ModelPicking.withRecent(recent, picked).joined(separator: "\n")
        if session { codeRecent = next } else { chatRecent = next }
        select(picked)
    }
}

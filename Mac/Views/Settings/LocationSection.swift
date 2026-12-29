import CereaCore
import SwiftUI

/// "Location": off, a place the user types, or where this Mac is.
struct LocationSection: View {
    let store: SettingsStore
    let current: CereaCore.Settings
    @State private var place = ""
    @FocusState private var typing: Bool

    /// The most the server takes.
    private static let longest = 100

    private var mode: String { current.locationMode ?? "off" }

    var body: some View {
        Section {
            Picker(L("Share my location"), selection: Binding(get: { mode }, set: { choose($0) })) {
                Text(L("Off")).tag("off")
                Text(L("A place I type")).tag("place")
                Text(L("Where this Mac is")).tag("device")
            }
            if mode == "place" {
                TextField(L("Place"), text: $place, prompt: Text(L("Torino, Italy")))
                    .focused($typing)
                    .onSubmit { commit() }
                    .onChange(of: typing) { _, now in if !now { commit() } }
            }
            if mode == "device" { device }
            SettingFailure(store: store, field: "location")
        } header: {
            Text(L("Location"))
        } footer: {
            Text(L("Answers about weather, local time and places nearby can then fit. When on, your location goes with every message to the company that runs the model."))
        }
        .onAppear { place = current.locationPlace ?? "" }
        .onChange(of: current.locationPlace) { _, new in if !typing { place = new ?? "" } }
        .onDisappear { if mode == "place" { commit() } }
    }

    @ViewBuilder private var device: some View {
        Text(L("Your position is rounded to about 1 km and read when you send a message."))
            .font(.footnote).foregroundStyle(.secondary)
        switch LocationReader.shared.state {
        case .idle: EmptyView()
        case .checking: Label(L("Asking macOS…"), systemImage: "location")
        case .available: Label(L("Location available."), systemImage: "location.fill")
        case .denied:
            Label(L("Location is off for Cerea, so nothing is shared. Allow it in System Settings, under Privacy & Security."),
                  systemImage: "location.slash")
        case .unavailable:
            Label(L("This Mac couldn't find its location, so nothing is shared."), systemImage: "location.slash")
        }
    }

    private func choose(_ next: String) {
        let typed = place.trimmingCharacters(in: .whitespacesAndNewlines)
        store.change(.location(mode: next, place: typed.isEmpty ? nil : String(typed.prefix(Self.longest))))
        if next != "device" { LocationReader.shared.forget() }
        // macOS asks for the permission now, not at the next message.
        if next == "device" { Task { _ = await LocationReader.shared.read() } }
    }

    private func commit() {
        let typed = String(place.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longest))
        guard typed != (current.locationPlace ?? "") else { return }
        store.change(.location(mode: mode, place: typed.isEmpty ? nil : typed))
    }
}

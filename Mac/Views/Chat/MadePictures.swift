import CereaCore
import SwiftUI

/// Pictures the assistant made: large enough to be looked at, each with what it was asked for.
struct MadePicturesView: View {
    let images: [ImageState]
    let actions: MacActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(images) { MadePicture(image: $0, actions: actions) }
        }
    }
}

private struct MadePicture: View {
    let image: ImageState
    let actions: MacActions

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CachedImage(id: image.id, data: image.data, fill: false) {
                ZStack {
                    Color.sunken
                    Image(systemName: "photo").textFont(22).foregroundStyle(Color.inkFaint)
                }
                .aspectRatio(PictureShape.of(id: image.id, data: image.data) ?? 4 / 3, contentMode: .fit)
            }
            .frame(maxWidth: 440, maxHeight: 360, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { if image.available { actions.openFile(image.id) } }
            .help(image.name)
            .contextMenu { FileMenu(id: image.id, actions: actions).disabled(!image.available) }
            .accessibilityElement()
            .accessibilityLabel(image.prompt.map { L("Picture: \($0)") } ?? image.name)
            .accessibilityAddTraits(.isImage)
            .accessibilityAction { if image.available { actions.openFile(image.id) } }
            .accessibilityAction(named: L("Save File…")) { if image.available { actions.saveFile(image.id) } }
            .overlay(alignment: .topTrailing) {
                if image.available {
                    IconButton(symbol: "arrow.down.circle", label: L("Save \(image.name)"), size: 13) { actions.saveFile(image.id) }
                        .background(Color.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: Radius.sm))
                        .padding(5)
                }
            }
            if let prompt = image.prompt, !prompt.isEmpty {
                Group {
                    Text(L("Prompt: \(prompt)")).selectableWhenPointed()
                    if let revised = image.revisedPrompt, !revised.isEmpty, revised != prompt {
                        Text(L("The model drew it from: \(revised)")).selectableWhenPointed()
                    }
                }
                .textFont(11).foregroundStyle(Color.inkFaint)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440, alignment: .leading)
            }
        }
    }
}

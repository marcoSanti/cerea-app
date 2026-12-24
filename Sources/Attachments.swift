import CereaCore
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

extension Attachment {
    var preview: PlatformImage? { isImage ? PlatformImage(data: data) : nil }
}

extension AttachmentRules {
    static func mime(for url: URL) -> String? {
        guard let t = UTType(filenameExtension: url.pathExtension) else { return nil }
        if t.conforms(to: .text) { return t.preferredMIMEType ?? "text/plain" }
        return t.preferredMIMEType
    }

    /// Images go up as JPEG or PNG at a sensible size (a camera HEIC is not accepted as it is).
    static func normalizedImage(_ data: Data, name: String) -> (data: Data, name: String, mime: String)? {
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let base = (name as NSString).deletingPathExtension
        guard let img = UIImage(data: data) else { return nil }
        var out = img
        if let small = reducedSize(width: img.size.width * img.scale, height: img.size.height * img.scale) {
            let size = CGSize(width: small.width, height: small.height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1                    // the size is in pixels, not points of this screen
            out = UIGraphicsImageRenderer(size: size, format: format).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        }
        if isPNG, let d = out.pngData() { return (d, base + ".png", "image/png") }
        guard let d = out.jpegData(compressionQuality: 0.85) else { return nil }
        return (d, base + ".jpg", "image/jpeg")
    }
}

/// The "+" in the composer: files, and photos when the model can look at them.
struct AttachButton: View {
    @Binding var attachments: [Attachment]
    let multimodal: Bool
    @Binding var error: String?
    @State private var showFiles = false
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button { showFiles = true } label: { Label("Files", systemImage: "doc") }
            if multimodal { Button { showPhotos = true } label: { Label("Photos", systemImage: "photo") } }
        } label: {
            Image(systemName: "plus").font(.system(size: 16, weight: .medium)).foregroundStyle(Color.inkMuted)
                .frame(width: 34, height: 34).background(Color.hoverFill, in: Circle())
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: multimodal ? [.item] : [.text, .pdf, .json, .xml, .item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls { addFile(url) }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 5, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for (i, item) in items.enumerated() {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                    addImage(data, name: "photo-\(attachments.count + i + 1)")
                }
                photoItems = []
            }
        }
    }

    private func addFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { error = "Could not read \(url.lastPathComponent)."; return }
        let name = url.lastPathComponent
        guard let mime = AttachmentRules.mime(for: url) else { error = "\(name) is not a type Cerea can read."; return }
        if mime.hasPrefix("image/") { addImage(data, name: name); return }
        if let why = AttachmentRules.refusal(name: name, mime: mime, size: data.count, multimodal: multimodal, current: attachments) { error = why; return }
        error = nil; attachments.append(Attachment(name: name, mime: mime, data: data))
    }

    private func addImage(_ data: Data, name: String) {
        guard let n = AttachmentRules.normalizedImage(data, name: name) else { error = "Could not read that image."; return }
        if let why = AttachmentRules.refusal(name: n.name, mime: n.mime, size: n.data.count, multimodal: multimodal, current: attachments) { error = why; return }
        error = nil; attachments.append(Attachment(name: n.name, mime: n.mime, data: n.data))
    }
}

/// What is about to be sent: image tiles and file chips, each removable.
struct AttachmentStrip: View {
    @Binding var attachments: [Attachment]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    ZStack(alignment: .topTrailing) {
                        if let img = a.preview {
                            Image(platformImage: img).resizable().scaledToFill().frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                                .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(Color.line))
                        } else {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text").foregroundStyle(Color.inkMuted)
                                Text(a.name).font(.system(size: 13)).foregroundStyle(Color.ink).lineLimit(1).frame(maxWidth: 160)
                            }
                            .padding(.horizontal, 10).frame(height: 36)
                            .background(Color.hoverFill, in: RoundedRectangle(cornerRadius: Radius.md))
                        }
                        Button { attachments.removeAll { $0.id == a.id } } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 17)).symbolRenderingMode(.palette)
                                .foregroundStyle(Color.surface, Color.inkMuted)
                        }.buttonStyle(.plain).offset(x: 6, y: -6)
                    }.padding(.top, 6).padding(.trailing, 6)
                }
            }
        }
    }
}

/// The files shown on a message that was sent.
struct FileChips: View {
    let files: [FileRef]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(files, id: \.self) { f in
                Label { Text(f.name).lineLimit(1) } icon: { Image(systemName: f.mime.hasPrefix("image/") ? "photo" : "doc.text") }
                    .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.hoverFill, in: Capsule())
            }
        }
    }
}

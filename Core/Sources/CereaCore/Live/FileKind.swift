import Foundation

/// The media type of a file that comes with its name only, as those a run made do.
public enum FileKind {
    private static let types: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "bmp": "image/bmp", "avif": "image/avif", "svg": "image/svg+xml", "pdf": "application/pdf",
        "txt": "text/plain", "md": "text/markdown", "csv": "text/csv", "html": "text/html", "json": "application/json",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "mp3": "audio/mpeg", "wav": "audio/wav", "m4a": "audio/mp4", "mp4": "video/mp4", "zip": "application/zip",
    ]
    /// Drawn as a picture in the chat.
    private static let pictures: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    public static func mime(of name: String) -> String {
        types[(name as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
    }

    static func isPicture(_ mime: String) -> Bool { pictures.contains(mime) }
}

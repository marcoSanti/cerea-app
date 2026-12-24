import Foundation

public struct FileVersion: Decodable, Hashable, Sendable, Identifiable {
    public struct BasedOn: Decodable, Hashable, Sendable {
        public var versionId: String?
        public var name: String
        public var contentKey: String
    }
    public var id: String
    public var name: String
    public var type: String
    public var size: Int?
    public var author: String?
    public var messageId: String?
    public var createdAt: String?
    /// A label, not unique.
    public var number: Int?
    public var current: Bool?
    /// Changes when the content does; the download's ETag. Not a checksum.
    public var contentKey: String
    public var withheld: Withheld?
    public var basedOn: BasedOn?
    public var available: Bool?
}

public struct ConversationFile: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var currentVersionId: String?
    @Lossy public var versions: [FileVersion]

    public var current: FileVersion? { versions.first { $0.id == currentVersionId } }
}

public enum UploadState: String, Sendable { case uploading, processing, ready, failed, used }

public struct Upload: Decodable, Hashable, Sendable, Identifiable {
    public struct Failure: Decodable, Hashable, Sendable {
        public var code: String
        public var detail: String
    }
    public var id: String
    public var name: String
    public var type: String
    public var size: Int
    public var offset: Int
    public var state: Open<UploadState>
    public var error: Failure?
    public var expiresAt: String?
}

import Foundation

/// One immutable, durable editor intent. This is deliberately not a
/// BackendMemoryInput: edits never rewrite a pending publication's retry body.
nonisolated struct BackendPrivatePostEdit: Codable, Sendable {
    let id: UUID
    let expectedRevision: Int?
    let location: BackendCoordinate
    let locationId: UUID
    let locationName: String
    let caption: String
    let mediaIds: [UUID]
    let capturedAt: String
    // Absent is a legacy frozen mutation (preserve); "" explicitly clears.
    var title: String? = nil
    /// Missing preserves old frozen requests. An empty array explicitly clears all bubbles.
    var inlineBubbles: [MapPostInlineBubble]? = nil
    var legacyBubbleMemberIds: [UUID]? = nil
    var postCompleted: Bool? = nil
    /// A precondition, never an instruction to change visibility. Omitted means private only.
    var expectedAudience: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, expectedRevision, location, locationId, locationName, caption, mediaIds, capturedAt, title, inlineBubbles
        case legacyBubbleMemberIds, postCompleted, expectedAudience
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        // Null explicitly means create, whereas zero addresses a legacy Post.
        try values.encode(expectedRevision, forKey: .expectedRevision)
        try values.encode(location, forKey: .location)
        try values.encode(locationId, forKey: .locationId)
        try values.encode(locationName, forKey: .locationName)
        try values.encode(caption, forKey: .caption)
        try values.encode(mediaIds, forKey: .mediaIds)
        try values.encode(capturedAt, forKey: .capturedAt)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encodeIfPresent(inlineBubbles, forKey: .inlineBubbles)
        try values.encodeIfPresent(legacyBubbleMemberIds, forKey: .legacyBubbleMemberIds)
        try values.encodeIfPresent(postCompleted, forKey: .postCompleted)
        try values.encodeIfPresent(expectedAudience, forKey: .expectedAudience)
    }
}

nonisolated struct BackendPrivateMapEditorMedia: Identifiable, Sendable {
    let metadata: BackendMedia
    /// Authenticated, account-scoped cache paths; never unsigned remote URLs.
    /// The editor must copy these if it needs an independent durable local file.
    let localURL: URL?
    let posterURL: URL?
    var id: UUID { metadata.id }
}

struct BackendPrivateMapEditorRecord: Identifiable {
    let memory: BackendMemory
    let post: RealPost
    /// Includes every server media ID even before local bytes are hydrated.
    let media: [BackendPrivateMapEditorMedia]
    var id: UUID { memory.id }
    var revision: Int { memory.editRevision ?? 0 }
}

nonisolated struct BackendPrivatePostSourceGroup: Codable, Sendable {
    let locationId: UUID
    let postIds: [UUID]
}

/// This wire format cannot publish, edit media/text, change the audience or
/// even rename a Post. A drag preserves its original optional place label.
nonisolated struct BackendPostSpatialEdit: Codable, Sendable {
    let id: UUID
    let expectedRevision: Int
    let location: BackendCoordinate
    let locationId: UUID
}

nonisolated struct BackendPostSpatialEditsRequest: Codable, Sendable {
    let mutationId: UUID
    let posts: [BackendPostSpatialEdit]
    let expectedSourceGroups: [BackendPrivatePostSourceGroup]
}

nonisolated struct BackendPrivatePostEditsRequest: Codable, Sendable {
    let mutationId: UUID
    let posts: [BackendPrivatePostEdit]
    let expectedSourceGroups: [BackendPrivatePostSourceGroup]

    init(mutationId: UUID, posts: [BackendPrivatePostEdit], expectedSourceGroups: [BackendPrivatePostSourceGroup] = []) {
        self.mutationId = mutationId
        self.posts = posts
        self.expectedSourceGroups = expectedSourceGroups
    }

    enum CodingKeys: String, CodingKey { case mutationId, posts, expectedSourceGroups }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mutationId = try values.decode(UUID.self, forKey: .mutationId)
        posts = try values.decode([BackendPrivatePostEdit].self, forKey: .posts)
        expectedSourceGroups = try values.decodeIfPresent([BackendPrivatePostSourceGroup].self, forKey: .expectedSourceGroups) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(mutationId, forKey: .mutationId)
        try values.encode(posts, forKey: .posts)
        if !expectedSourceGroups.isEmpty { try values.encode(expectedSourceGroups, forKey: .expectedSourceGroups) }
    }
}

nonisolated struct BackendPrivatePostEditsResponse: Decodable, Sendable {
    let posts: [BackendMemory]
}

/// Import/normalization belongs to the durable editor. Uploading must reuse
/// those exact bytes, not transcode a different file on an uncertain retry.
nonisolated enum BackendPrivateMapEditorMediaIO {
    @concurrent
    static func photoPayload(at url: URL) async throws -> (data: Data, mimeType: String) {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0, bytes <= 10 * 1_024 * 1_024 else { throw CocoaError(.fileReadTooLarge) }
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        guard data.count == bytes else { throw CocoaError(.fileReadCorruptFile) }
        let mimeType: String
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { mimeType = "image/png" }
        else if data.starts(with: [255, 216, 255]) { mimeType = "image/jpeg" }
        else { throw CocoaError(.fileReadCorruptFile) }
        return (data, mimeType)
    }

    @concurrent
    static func cacheVideo(at url: URL, media: BackendMedia, disk: BackendMediaDisk) async throws -> (URL, URL?) {
        try Task.checkCancellation()
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0, bytes <= PublishVideoNormalizer.maximumFileBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        let data = try Data(contentsOf: url)
        guard data.count == bytes else { throw CocoaError(.fileReadCorruptFile) }
        let cached = try await disk.write(data, for: media.id, mimeType: media.mimeType)
        return (cached, try await disk.cachedPosterURL(for: media.id))
    }
}

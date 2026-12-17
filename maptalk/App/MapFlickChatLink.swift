import Foundation
#if DEBUG
import OSLog
#endif

/// A contact pointer, never a membership token or message payload.
nonisolated enum MapFlickChatLink {
    private static let prefix = "mapflick://chat/"

    static func url(for peerID: UUID) -> URL {
        // The constant scheme/host and Foundation UUID string need no escaping.
        URL(string: prefix + peerID.uuidString.lowercased())!
    }

    static func peerID(from url: URL) -> UUID? {
        peerID(from: url, prefix: prefix)
    }

    fileprivate static func peerID(from url: URL, prefix: String) -> UUID? {
        // Only accept this exact ASCII wire shape. Decoding URL.path first
        // would accidentally allow escaped separators/UUIDs and other aliases.
        let source = url.absoluteString
        guard url.baseURL == nil, source.utf8.count == prefix.utf8.count + 36,
              source.prefix(prefix.count).lowercased() == prefix else { return nil }
        let token = String(source.dropFirst(prefix.count))
        guard let id = UUID(uuidString: token), token.lowercased() == id.uuidString.lowercased()
        else { return nil }
        return id
    }

    enum Destination: Equatable { case chat, friendCard }
    struct Request: Identifiable, Equatable {
        let id = UUID() // Reopening the same link is a new user intent.
        let peerID: UUID
        let destination: Destination
    }

    static func request(from url: URL) -> Request? {
        if let peer = peerID(from: url) { return .init(peerID: peer, destination: .chat) }
        if let peer = MapFlickFriendLink.peerID(from: url) { return .init(peerID: peer, destination: .friendCard) }
        return nil
    }

    // Count the three delivery stages in simulator diagnostics without
    // logging any URLs, people, handles or message content.
    static func logReceived() {
#if DEBUG
        Logger(subsystem: "com.chengsi.maptalk", category: "ChatLink").info("Scene received contact link")
#endif
    }
    static func logResolution() {
#if DEBUG
        Logger(subsystem: "com.chengsi.maptalk", category: "ChatLink").info("Resolving contact in active session")
#endif
    }
    static func logOpened() {
#if DEBUG
        Logger(subsystem: "com.chengsi.maptalk", category: "ChatLink").info("Verified contact selected in Chats")
#endif
    }
}

/// Receiving this card reads one known contact; it is not an invitation to the
/// beta, a directory search, or permission to send/accept a friend request.
nonisolated enum MapFlickFriendLink {
    private static let prefix = "mapflick://friend/"

    static func url(for peerID: UUID) -> URL {
        URL(string: prefix + peerID.uuidString.lowercased())!
    }

    static func peerID(from url: URL) -> UUID? {
        MapFlickChatLink.peerID(from: url, prefix: prefix)
    }
}

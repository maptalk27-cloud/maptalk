import Foundation

/// An anchor into the *plain body*, never the displayed title + body.
/// Membership identifies exact memories (one POI visit or one Post), not places.
nonisolated struct MapPostInlineBubble: Codable, Hashable, Sendable {
    var offset: Int
    var memberIds: [UUID]

    static let maxGroups = 16
    static let maxMembers = 32
    static let maxTotalMembers = 128
}

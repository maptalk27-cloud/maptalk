import SwiftUI

/// Allow the shared card to read one selected private Post on the owner's map.
/// This is deliberately absent from feeds, guest views, snapshots and all sibling cards.
struct OwnerMapPostBubbleRead {
    private let parentID: UUID
    private let ownerID: UUID
    private let session: ObjectIdentifier?
    private enum Source {
        case inline(MapInlineMemoryDocument)
        case original(localMembers: [UUID]?)
    }
    private let source: Source

    @MainActor init?(entry: ProfileATrialEntry, guestView: Bool, in env: AppEnvironment) {
        guard !guestView, !entry.isGuestProjection, entry.kind == .post, entry.isPrivate,
              let post = entry.post, post.visibility == .privateOnly,
              post.userId == env.currentUser.id, env.myMapArchive.currentUserID == post.userId else { return nil }
        if let backend = env.backend, backend.isActive, backend.user.id == post.userId,
           entry.ownerOriginalBubbleIDs != nil || post.capsuleId != nil || backend.ownedMemories[post.id]?.cluster != nil {
            // The Post projection can lose its capsuleId when moving from published
            // to private. Reading still requires the actual private parent below.
            source = .original(localMembers: entry.ownerOriginalBubbleIDs)
        } else {
            guard post.capsuleId == nil, let groups = post.inlineBubbles, !groups.isEmpty else { return nil }
            let document = MapInlineMemoryDocument(caption: post.inlineBubbleBody ?? post.message ?? "", inlineBubbles: groups)
            guard !document.groups.isEmpty else { return nil }
            source = .inline(document)
        }
        parentID = post.id
        ownerID = post.userId
        session = env.backend.map(ObjectIdentifier.init)
    }

    @MainActor private func matches(_ post: RealPost, in env: AppEnvironment) -> Bool {
        guard post.id == parentID, post.userId == ownerID, post.visibility == .privateOnly,
              env.currentUser.id == ownerID, env.myMapArchive.currentUserID == ownerID,
              session == env.backend.map(ObjectIdentifier.init) else { return false }
        if let backend = env.backend {
            guard backend.isActive, backend.user.id == ownerID, !backend.privateMapEditorDeletedIDs.contains(parentID) else { return false }
            if let current = backend.ownedMemories[parentID] {
                guard current.ownerId == ownerID, current.owner.id == ownerID, current.kind == "reel",
                      current.visibility == "private" else { return false }
            }
        }
        return true
    }

    @MainActor func document(for post: RealPost, in env: AppEnvironment) -> MapInlineMemoryDocument? {
        guard case .inline(let document) = source, post.capsuleId == nil,
              matches(post, in: env), env.backend?.ownedMemories[parentID]?.cluster == nil else { return nil }
        return document
    }

    /// A recognized but temporarily unavailable original never falls back to a
    /// generic journey/archive or a published replay. Empty is an intentional edit.
    func handlesOriginal(_ post: RealPost) -> Bool {
        guard case .original = source else { return false }
        return post.id == parentID && post.userId == ownerID && post.visibility == .privateOnly
    }

    @MainActor func original(for post: RealPost, in env: AppEnvironment) -> (BackendStore, BackendCluster, [UUID])? {
        guard case .original(let local) = source, matches(post, in: env),
              let backend = env.backend, let row = backend.ownedMemories[parentID],
              let cluster = row.cluster, cluster.id == parentID,
              let frozen = backend.readableOwnerLegacyMemberIDs(in: row) else { return nil }
        let ids = local ?? frozen
        return ids.isEmpty ? nil : (backend, cluster, ids)
    }
}

extension EnvironmentValues {
    @Entry var ownerMapPostBubbleRead: OwnerMapPostBubbleRead? = nil
}

import SwiftUI

/// The *exact response* for this reader opening, not a pointer into the general
/// feed cache (or an owner's private archive). Never transfer it between logins.
struct PublishedPostReadGrant {
    let session: ObjectIdentifier
    let viewer: UUID
    let row: BackendMemory

    @MainActor init(backend: BackendStore, row: BackendMemory) {
        session = ObjectIdentifier(backend)
        viewer = backend.user.id
        self.row = row
    }
}

extension EnvironmentValues {
    @Entry var publishedPostReadGrant: PublishedPostReadGrant? = nil
    @Entry var allowsPublishedBubbleAccess: Bool = true
}

/// The attachment is part of the Post, not its video playback state. The
/// selected shared reader has already authorized its parent; an author has
/// their own confirmed publication locally. Neither needs a second request.
@MainActor
enum PublishedPostBubbleAccess {
    static func parent(for post: RealPost, backend: BackendStore?,
                       grant: PublishedPostReadGrant?, snapshot: SharedPostAuthority?) -> BackendMemory? {
        guard snapshot == nil, let backend, backend.isActive else { return nil }
        let source: BackendMemory?
        if post.userId == backend.user.id {
            source = backend.ownedMemories[post.id]
        } else if let grant, grant.session == ObjectIdentifier(backend), grant.viewer == backend.user.id {
            source = grant.row
        } else { return nil }
        guard var row = source, row.id == post.id, row.ownerId == post.userId, row.owner.id == post.userId,
              row.kind == "reel", row.visibility == "public" || row.visibility == "friends",
              row.moderationStatus == nil || row.moderationStatus == "approved",
              !backend.privateMapEditorDeletedIDs.contains(row.id), let groups = row.inlineBubbles else { return nil }
        // A member deleted on this device must not leave a stale badge/count
        // in the owner's older parent. For guests the server already filtered
        // membership; this local exclusion only ever removes information.
        row.inlineBubbles = groups.compactMap { group in
            let ids = group.memberIds.filter { !backend.privateMapEditorDeletedIDs.contains($0) }
            return ids.isEmpty ? nil : .init(offset: group.offset, memberIds: ids)
        }
        return row.inlineBubbles?.isEmpty == false ? row : nil
    }
}

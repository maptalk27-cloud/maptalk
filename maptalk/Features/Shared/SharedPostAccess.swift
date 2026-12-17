import SwiftUI

/// Snapshots inherit the publication of their Bubble, not the permissions of
/// a live Post whose ID happens to match an embedded memory.
struct SharedPostAuthority: Equatable {
    let id: UUID
    let owner: UUID
    init(id: UUID, owner: UUID) { self.id = id; self.owner = owner }
    init?(_ journey: JourneyPost?) {
        guard let journey, journey.isPublishedSnapshot else { return nil }
        self.init(id: journey.id, owner: journey.userId)
    }
}

extension EnvironmentValues {
    @Entry var snapshotPostAuthority: SharedPostAuthority? = nil
    @Entry var authorizedPostAncestor: SharedPostAuthority? = nil
    @Entry var sharedPostPageSelected: Bool = true
    @Entry var sharedPostDidOpen: ((UUID) -> Void)? = nil
}

/// An attachment already on disk is not an access grant. Do not mount the
/// media/player tree until this opening is authorized. The owner's offline
/// notebook and the demo do not need a network round-trip.
private struct SharedPostAccess: ViewModifier {
    @Environment(\.appEnv) private var env
    @Environment(\.scenePhase) private var phase
    @Environment(\.authorizedPostAncestor) private var ancestor
    @Environment(\.sharedPostDidOpen) private var didOpen
    @State private var grant: PublishedPostReadGrant?
    @State private var unavailable: SharedPostAuthority?
    @State private var attempt = 0
    let authority: SharedPostAuthority?
    let active: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let key = authority, let store = env.backend, key.owner != store.user.id, key != ancestor {
            Group {
                if let grant, grant.session == ObjectIdentifier(store), grant.viewer == store.user.id,
                   grant.row.id == key.id, grant.row.ownerId == key.owner, phase == .active, active {
                    content.environment(\.authorizedPostAncestor, key)
                        .environment(\.publishedPostReadGrant, grant)
                } else if unavailable == key {
                    Button("Post unavailable · Retry") { attempt += 1 }
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: Request(key: key, session: ObjectIdentifier(store),
                              active: active && phase == .active, attempt: attempt)) {
                let currentAttempt = attempt
                grant = nil
                unavailable = nil
                guard active, phase == .active else { return }
                do {
                    let row = try await store.readSharedPostForOpening(key.id, ownerID: key.owner)
                    guard !Task.isCancelled, currentAttempt == attempt, store.isActive else { return }
                    if let row {
                        grant = .init(backend: store, row: row)
                        didOpen?(key.id)
                    } else { unavailable = key }
                } catch {
                    if !Task.isCancelled, currentAttempt == attempt { unavailable = key }
                }
            }
            .onReceive(store.publicContentChanges) { ids in
                if ids.contains(key.id) { grant = nil; unavailable = key }
                else if grant?.row.inlineBubbles?.contains(where: { !ids.isDisjoint(with: $0.memberIds) }) == true {
                    grant = nil; attempt &+= 1
                }
            }
            .onReceive(store.inlineBubbleAccessChanges) { _ in
                // Friendship can hide/show members even if the Post is public.
                // Never keep the old member badges across the scope change.
                grant = nil; attempt &+= 1
            }
        } else {
            content
        }
    }
    private struct Request: Equatable {
        let key: SharedPostAuthority; let session: ObjectIdentifier; let active: Bool; let attempt: Int
    }
}

extension View {
    func checkingSharedPost(_ authority: SharedPostAuthority?, active: Bool = true) -> some View {
        modifier(SharedPostAccess(authority: authority, active: active))
    }
}

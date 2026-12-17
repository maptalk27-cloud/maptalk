import SwiftUI

/// A published Journey's members belong to the frozen parent, not to the
/// live Posts/visits whose IDs they once shared. Every Post host opens this
/// same child without replacing its current card, selection or map camera.
struct PublishedLegacyBubbleReplay: View {
    let snapshot: JourneyPost
    let userProvider: (UUID) -> User?
    @Environment(\.appEnv) private var environment

    var body: some View {
        if let backend = environment.backend, snapshot.isPublishedSnapshot {
            FrozenReplay(backend: backend, parentID: snapshot.id, owner: snapshot.userId,
                         userProvider: userProvider)
                .id(ObjectIdentifier(backend))
        } else {
            // A detached/shared preview is not the viewer's signed-in grant.
            PostBubbleReplayStatus(loading: false, retry: nil)
        }
    }
}

private struct FrozenReplay: View {
    let backend: BackendStore
    let parentID: UUID
    let owner: UUID
    let userProvider: (UUID) -> User?
    @Environment(\.scenePhase) private var phase
    @State private var generation = 0
    @State private var scope: MapJourneyScope?
    @State private var loading = true
    @State private var denied = false
    @State private var failedPage: UUID?

    var body: some View {
        Group {
            if !backend.isActive {
                PostBubbleReplayStatus(loading: false, retry: nil)
            } else if phase == .active, let scope {
                PostBubbleReplayMap(scope: scope, userProvider: userProvider,
                                    loadPage: hydrate, failedPage: failedPage)
            } else {
                PostBubbleReplayStatus(loading: loading, retry: retry)
            }
        }
        .task(id: generation) {
            let ticket = generation
            guard phase == .active, backend.isActive, !denied else { return }
            do {
                if owner != backend.user.id {
                    guard try await backend.readSharedPostForOpening(parentID, ownerID: owner) != nil else {
                        if isCurrent(ticket) { deny() }
                        return
                    }
                }
                guard isCurrent(ticket) else { return }
                scope = backend.publishedFrozenReplayScope(parentID, owner: owner)
                loading = false
            } catch {
                if isCurrent(ticket) { scope = nil; loading = false }
            }
        }
        .onChange(of: phase) { _, _ in retry() }
        .onReceive(backend.publicContentChanges) { ids in
            if ids.contains(parentID) { deny() }
        }
        .onReceive(backend.inlineBubbleAccessChanges) { _ in retry() }
    }

    private func isCurrent(_ ticket: Int) -> Bool {
        !Task.isCancelled && backend.isActive && phase == .active && generation == ticket
    }
    private func retry() {
        denied = false; scope = nil; failedPage = nil; loading = true; generation &+= 1
    }
    private func deny() {
        denied = true; scope = nil; failedPage = nil; loading = false; generation &+= 1
    }
    private func hydrate(_ member: UUID) async {
        let ticket = generation
        failedPage = nil
        do {
            try await backend.hydratePublishedFrozenPage(parentID, owner: owner, memberID: member)
            guard isCurrent(ticket) else { return }
            scope = backend.publishedFrozenReplayScope(parentID, owner: owner)
        } catch {
            guard isCurrent(ticket) else { return }
            switch error {
            case BackendClientError.unauthorized: deny()
            case let BackendClientError.http(status, _, _) where [401, 403, 404, 410].contains(status):
                // Re-check the parent; one missing media file alone should
                // not erase the other frozen memories.
                if owner != backend.user.id {
                    do {
                        guard try await backend.readSharedPostForOpening(parentID, ownerID: owner) != nil else {
                            if isCurrent(ticket) { deny() }
                            return
                        }
                    } catch { if isCurrent(ticket) { retry() }; return }
                }
                if isCurrent(ticket) { failedPage = member }
            default: failedPage = member
            }
        }
    }
}

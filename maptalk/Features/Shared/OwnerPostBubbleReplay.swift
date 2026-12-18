import Combine
import MapKit
import SwiftUI

struct OwnerPostBubbleSelection: Identifiable {
    enum Source { case linked, original(frozenIDs: Set<UUID>) }
    let id = UUID()
    let parentID: UUID
    var parentTitle: String? = nil
    let owner: UUID
    let ids: [UUID]
    let source: Source

    var originalIDs: Set<UUID> {
        if case .original(let ids) = source { return ids }
        return []
    }

    /// Choosing another standalone memory must never substitute today's live
    /// row for an unavailable historical snapshot with the same identity.
    func ordered<Row>(frozen: [UUID: Row], linked: [UUID: Row], frozenIDs: Set<UUID>, order: [UUID]? = nil) -> [Row] {
        var seen = Set<UUID>()
        return (order ?? ids).compactMap { id in
            guard id != parentID, seen.insert(id).inserted else { return nil }
            return frozenIDs.contains(id) ? frozen[id] : linked[id]
        }
    }
}

/// Owner-only read path. A new draft can be local and have no server parent.
/// A withdrawn snapshot, however, is read through its original parent only.
struct OwnerPostBubbleReplay: View {
    let selection: OwnerPostBubbleSelection
    let parentIsCurrent: () -> Bool
    @State private var undo: (id: UUID, before: [UUID], after: [UUID])?
    struct Import {
        let coordinate: CLLocationCoordinate2D
        let budget: Int
        let catalog: () -> [MapPostInlineMember]
        let isCurrent: ([UUID]) -> Bool
        let save: ([UUID], [UUID]) -> Void
    }
    var authorImport: Import? = nil
    @State private var imported: [UUID]?
    private var memberIDs: [UUID] { imported ?? selection.ids }
    @Environment(\.appEnv) private var env
    @Environment(\.scenePhase) private var phase
    @State private var scope: MapJourneyScope?
    @State private var failedPage: UUID?
    @State private var denied = Set<UUID>()
    @State private var loading = true
    @State private var retryGeneration = 0
    @State private var retryAllowedIDs: Set<UUID>?

    private var allowed: Bool {
        guard phase == .active, env.currentUser.id == selection.owner,
              env.myMapArchive.currentUserID == selection.owner,
              authorImport?.isCurrent(memberIDs) ?? parentIsCurrent() else { return false }
        guard let backend = env.backend else {
            if case .original = selection.source { return false }
            return true
        }
        guard backend.isActive, backend.user.id == selection.owner,
              !backend.privateMapEditorDeletedIDs.contains(selection.parentID) else { return false }
        let parent = backend.ownedMemories[selection.parentID]
        if let parent, parent.ownerId != selection.owner || parent.owner.id != selection.owner ||
               (parent.visibility != "private" && (authorImport == nil || !backend.supportsSharedPostEditing)) || parent.kind != "reel" { return false }
        if case .original = selection.source {
            guard retryAllowedIDs?.contains(selection.parentID) != false,
                  let parent, parent.cluster?.id == selection.parentID,
                  backend.readableOwnerLegacyMemberIDs(in: parent) != nil else { return false }
        }
        return true
    }

    private var frozenIDs: Set<UUID> {
        guard case .original = selection.source else { return [] }
        return selection.originalIDs.union(env.backend?.ownedMemories[selection.parentID]?.cluster?.members.map(\.id) ?? [])
    }

    var body: some View {
        Group {
            if allowed, selection.ids.isEmpty, let authorImport {
                importPicker(authorImport)
            } else if allowed, let scope {
                PostBubbleReplayMap(scope: scope, userProvider: env.user(for:), loadPage: hydrate, failedPage: failedPage,
                                    importPicker: authorImport.map { access in { importPicker(access) } },
                                    removeOne: authorImport.map { access in { id in
                                        let before = memberIDs, after = before.filter { $0 != id }
                                        if updateMembers(after, replacing: before, with: access) {
                                            undo = (UUID(), before, after)
                                        }
                                    } }, undoRemoval: undo.flatMap { event in authorImport.map { access in {
                                        _ = updateMembers(event.before, replacing: event.after, with: access)
                                    } } }, removePlace: authorImport.map { access in { visits in
                                        let previous = memberIDs
                                        updateMembers(previous.filter { !visits.contains($0) }, replacing: previous, with: access)
                                    } })
            } else {
                PostBubbleReplayStatus(loading: allowed && loading, retry: {
                    failedPage = nil
                    loading = true
                    retryGeneration &+= 1
                })
            }
        }
        .onReceive(env.myMapArchive.privateSnapshots) { _ in refresh() }
        .onReceive(env.backend?.inlineBubbleAccessChanges.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in refresh() }
        .onChange(of: phase) { _, _ in refresh() }
        .onChange(of: memberIDs) { _, _ in refresh() }
        .task(id: undo?.id) {
            guard let id = undo?.id else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, undo?.id == id { undo = nil }
        }
        .task(id: retryGeneration) {
            guard retryGeneration > 0, phase == .active, selection.owner == env.currentUser.id,
                  selection.owner == env.myMapArchive.currentUserID,
                  authorImport?.isCurrent(memberIDs) ?? parentIsCurrent() else { return }
            if let backend = env.backend {
                guard backend.isActive, backend.user.id == selection.owner else { loading = false; return }
                do {
                    let keys = Set(memberIDs).subtracting(frozenIDs).union([selection.parentID])
                    let found = try await backend.retryOwnerBubbleMetadata(ids: keys)
                    guard !Task.isCancelled else { return }
                    retryAllowedIDs = found
                } catch { if !Task.isCancelled { loading = false }; return }
            }
            denied.removeAll()
            refresh()
        }
    }

    private func importPicker(_ access: Import) -> AnyView {
        let initial = memberIDs
        return AnyView(MapInlineAuthorPicker(items: access.catalog(), initial: initial, budget: access.budget,
            title: "Import check-ins", requiresSelection: initial.isEmpty,
            source: selection,
            parentIsCurrent: { allowed && access.isCurrent(initial) }) { ids in
                updateMembers(ids, replacing: initial, with: access)
            })
    }

    @discardableResult private func updateMembers(_ ids: [UUID], replacing previous: [UUID], with access: Import) -> Bool {
        guard allowed, memberIDs == previous, access.isCurrent(previous), ids != previous else { return false }
        undo = nil
        access.save(previous, ids)
        imported = ids
        retryAllowedIDs = nil
        return true
    }

    private func refresh() {
        defer { loading = false }
        guard allowed else { scope = nil; return }
        guard !selection.ids.isEmpty else { return }
        let order = memberIDs
        let frozen = frozenIDs
        let desired = Set(order).subtracting(denied)
        let candidates = desired.subtracting(frozen)
        let liveIDs = retryAllowedIDs.map { candidates.intersection($0) } ?? candidates
        let backend = env.backend
        let live = backend?.ownerInlineBubbleItems(parentID: selection.parentID, memberIDs: liveIDs) ??
            MapPostInlineMember.ownItems(snapshot: env.myMapArchive.privateSnapshots.value,
                owner: selection.owner, excluding: selection.parentID, confirmed: liveIDs)
        let linked = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        let saved = desired.isDisjoint(with: frozen) ? [] : (backend?.ownerLegacyBubbleItems(parentID: selection.parentID, memberIDs: desired) ?? [])
        let originals = Dictionary(uniqueKeysWithValues: saved.filter { desired.contains($0.id) }.map { ($0.id, $0) })
        let rows = selection.ordered(frozen: originals, linked: linked, frozenIDs: frozen, order: order)
        guard let first = rows.first else {
            if memberIDs.isEmpty, let authorImport {
                let journey = JourneyPost(id: selection.id, userId: selection.owner, title: selection.parentTitle ?? "", content: "",
                    coordinate: authorImport.coordinate, createdAt: .now, reels: [], pois: [], likes: [], comments: [])
                scope = MapJourneyScope(journey: journey, userProvider: env.user(for:), storyItems: [])
            } else { scope = nil }
            return
        }
        let parent = backend?.ownedMemories[selection.parentID]
        let anchor = parent.map { CLLocationCoordinate2D(latitude: $0.location.latitude, longitude: $0.location.longitude) }
        scope = PublishedInlineReplayProjection.scope(id: selection.id, owner: selection.owner,
            title: selection.parentTitle ?? "", coordinate: authorImport?.coordinate ?? anchor ?? first.record.coordinate,
            date: parent?.activityDate ?? first.record.timestamp, rows: rows, project: { member in
                switch member.record.kind {
                case let .poi(place): return (member.id, place, nil)
                case let .reel(post): return (member.id, nil, post)
                case .journey: return (member.id, nil, nil)
                }
            }, user: env.user(for:))
    }

    private func hydrate(_ id: UUID) async {
        guard allowed, let backend = env.backend,
              scope?.storyItem(for: id) != nil else { return }
        failedPage = nil
        do {
            if frozenIDs.contains(id) {
                try await backend.hydrateOwnerLegacyPage(parentID: selection.parentID, memberID: id)
                guard !Task.isCancelled, allowed else { return }
                refresh()
            } else {
                let available = try await backend.hydrateOwnerInlinePage(parentID: selection.parentID, memberID: id)
                guard !Task.isCancelled, allowed else { return }
                if !available { denied.insert(id) }
                refresh()
            }
        } catch is CancellationError {
            if !Task.isCancelled { refresh() }
        } catch {
            guard !Task.isCancelled, allowed else { return }
            switch error {
            case BackendClientError.unauthorized: denied.formUnion(memberIDs); refresh()
            case let BackendClientError.http(status, _, _) where [401, 403, 404, 410].contains(status):
                denied.insert(id); refresh()
            default: failedPage = id
            }
        }
    }
}

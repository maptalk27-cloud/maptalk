import Combine
import Foundation
import Observation

/// Per signed-in session, per Post. The map, pager and player do not observe
/// these writes: only the two controls for this particular Post change.
@MainActor
final class PostReactionStore {
    private let isDemo: Bool
    private var rows: [UUID: PostReaction] = [:]
    private var changes: AnyCancellable?

    init(backend: BackendStore?) {
        isDemo = backend == nil
        changes = backend?.publicContentChanges.sink { [weak self] ids in
            for id in ids { self?.rows.removeValue(forKey: id)?.invalidate() }
        }
    }

    func endSession() {
        changes?.cancel()
        changes = nil
        for row in rows.values { row.invalidate() }
        rows.removeAll()
    }

    func row(id: UUID, seed: PostLikeSummary?, demoIDs: [UUID], me: UUID) -> PostReaction {
        if let existing = rows[id] { return existing }
        let initial = isDemo ? PostLikeSummary(liked: demoIDs.contains(me), count: Set(demoIDs).count) : seed
        let row = PostReaction(id: id, seed: initial, isDemo: isDemo)
        if rows.count >= 256 {
            rows = rows.filter { $0.value.busy || $0.value.lastUse > Date().addingTimeInterval(-120) }
        }
        rows[id] = row
        return row
    }
}

@MainActor @Observable
final class PostReaction {
    let id: UUID
    let isDemo: Bool
    private var confirmed: PostLikeSummary?
    private var desired: Bool?
    private(set) var invalidated = false
    @ObservationIgnored private var read: Task<PostLikeSummary, Error>?
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var needsVerification = false
    @ObservationIgnored private var checkedAt = Date.distantPast
    @ObservationIgnored private(set) var lastUse = Date()
    var busy: Bool { writing || read != nil }

    init(id: UUID, seed: PostLikeSummary?, isDemo: Bool = false) {
        self.id = id
        self.isDemo = isDemo
        confirmed = seed
    }

    var visible: PostLikeSummary? {
        guard let confirmed else { return nil }
        guard let desired, desired != confirmed.liked else { return confirmed }
        return .init(liked: desired, count: max(0, confirmed.count + (desired ? 1 : -1)))
    }

    func invalidate() {
        invalidated = true
        revision &+= 1
        read?.cancel(); read = nil
        confirmed = nil; desired = nil
    }

    func refresh(backend: BackendStore?) async throws {
        lastUse = Date()
        guard !invalidated else { throw CancellationError() }
        guard !isDemo, !writing else { return }
        guard let backend, backend.isActive else { throw CancellationError() }
        guard backend.supportsPostLikes != false else {
            throw BackendClientError.message("Post likes aren’t available on this server yet.")
        }
        if !needsVerification, confirmed != nil, Date().timeIntervalSince(checkedAt) < 45 { return }
        let version = revision
        let id = id
        let task = read ?? Task { @MainActor in try await backend.api.postLike(id) }
        read = task
        defer { if revision == version { read = nil } }
        let result: PostLikeSummary
        do { result = try await task.value }
        catch {
            if case let BackendClientError.http(status, _, _) = error, [403, 404, 410].contains(status),
               revision == version { confirmed = nil }
            throw error
        }
        guard !invalidated, backend.isActive, version == revision, !writing else { return }
        guard result.count >= (result.liked ? 1 : 0) else { throw invalidResult }
        checkedAt = Date()
        needsVerification = false
        confirmed = result
    }

    func toggle(backend: BackendStore?) async throws {
        guard !invalidated else { throw CancellationError() }
        if !isDemo {
            guard let backend, backend.isActive else { throw CancellationError() }
            guard backend.supportsPostLikes != false else {
                throw BackendClientError.message("Post likes aren’t available on this server yet.")
            }
            if confirmed == nil || needsVerification { try await refresh(backend: backend) }
        }
        guard let visible else { throw invalidResult }
        lastUse = Date()
        desired = !visible.liked
        guard !writing else { return }
        writing = true
        revision &+= 1
        read?.cancel(); read = nil
        defer { writing = false; desired = nil }
        do {
            while let requested = desired, requested != confirmed?.liked {
                let reply: PostLikeSummary
                if isDemo {
                    guard let next = self.visible else { throw invalidResult }
                    reply = next
                } else {
                    guard let backend, backend.isActive else { throw CancellationError() }
                    reply = try await backend.api.setPostLike(id, liked: requested)
                    guard backend.isActive else { throw CancellationError() }
                }
                guard !invalidated else { throw CancellationError() }
                guard reply.liked == requested, reply.count >= (requested ? 1 : 0) else { throw invalidResult }
                confirmed = reply
                checkedAt = Date()
            }
        } catch {
            // A lost response can follow a successful write. Re-read before
            // sending another intent; never queue a Like/retry in background.
            if !isDemo { needsVerification = true; checkedAt = .distantPast }
            throw error
        }
    }

    private var invalidResult: BackendClientError {
        .message("Couldn’t confirm this Post’s likes. Please try again.")
    }
}

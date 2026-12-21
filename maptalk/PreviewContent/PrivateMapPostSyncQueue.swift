import Foundation

/// Keep the original text locally. This is an editing issue, not an offline error.
enum PrivatePostTextIssue: LocalizedError {
    case title, placeName, caption, inlineBubbles

    static func issue(in record: MapEditablePostRecord) -> Self? {
        let name = record.placeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && PostLocationPolicy.normalizedName(name) == nil { return .placeName }
        if let title = record.title, title.utf16.count > 120 || title.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }) { return .title }
        if record.caption.utf16.count > 2_200 { return .caption }
        if let bubbles = record.inlineBubbles, !bubbles.isEmpty {
            guard bubbles.count <= MapPostInlineBubble.maxGroups,
                  bubbles.reduce(0, { $0 + $1.memberIds.count }) <= MapPostInlineBubble.maxTotalMembers else { return .inlineBubbles }
            let units = Array(record.caption.utf16)
            var previous = 0
            for bubble in bubbles {
                guard bubble.offset >= previous, bubble.offset <= units.count,
                      bubble.offset == units.count || !(0xDC00...0xDFFF).contains(units[bubble.offset]),
                      !bubble.memberIds.isEmpty, bubble.memberIds.count <= MapPostInlineBubble.maxMembers,
                      Set(bubble.memberIds).count == bubble.memberIds.count, !bubble.memberIds.contains(record.id)
                else { return .inlineBubbles }
                previous = bubble.offset
            }
        }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .title: "To sync, use a single-line title of up to 120 characters without control characters."
        case .placeName: "To sync, use a single-line place name of up to 80 characters."
        case .caption: "To sync, shorten the body to 2,200 characters."
        case .inlineBubbles: "Check the memories or position in this Bubble before syncing."
        }
    }
}

/// Independent from the publication outbox: an edit never changes the bytes
/// of an older publish retry. Desired UI state and a frozen request coexist.
nonisolated struct PrivateMapPostSyncQueue: Codable, Sendable {
    struct Acknowledgement: Codable, Sendable {
        var record: MapEditablePostRecord
        var revision: Int
        var hasServerLocationIdentity = true
    }

    struct Mutation: Codable, Sendable {
        let id: UUID
        let records: [MapEditablePostRecord]
        let expectedRevisions: [UUID: Int]
        var expectedSourceGroups: [BackendPrivatePostSourceGroup] = []
        /// Once media has uploaded this exact body is written before sending.
        var posts: [BackendPrivatePostEdit]?
        /// Non-nil means a frozen position-only CAS. Never send its records
        /// through the legacy full-content route, including after a relaunch.
        var spatialPosts: [BackendPostSpatialEdit]? = nil
    }

    var acknowledged: [UUID: Acknowledgement] = [:]
    var uploadedMedia: [UUID: BackendMedia] = [:]
    var inFlight: Mutation?
    var conflict: String?
    var pendingWholeGroupRecordIDs: Set<UUID> = []
    var importedProfileLayout: Bool?
    /// User-chosen recovery never declares an uncertain request uncommitted.
    /// Keep its exact snapshot for recovery; it is not automatically replayed.
    var recoveredMutations: [Mutation] = []
}

@MainActor
extension PrivateMapPostSyncQueue {
    func needsSync(_ record: MapEditablePostRecord) -> Bool {
        guard let acknowledged = acknowledged[record.id] else { return !record.isPlacementOnly }
        if acknowledged.record.isPlacementOnly || record.isPlacementOnly {
            return !Self.samePosition(record, acknowledged.record)
        }
        return !Self.sameContent(record, acknowledged.record)
    }

    static func samePosition(_ lhs: MapEditablePostRecord, _ rhs: MapEditablePostRecord) -> Bool {
        lhs.locationID == rhs.locationID && lhs.latitude == rhs.latitude && lhs.longitude == rhs.longitude
    }

    /// Disk-cache paths and signed-media readiness are not authored changes.
    static func sameContent(_ lhs: MapEditablePostRecord, _ rhs: MapEditablePostRecord) -> Bool {
        lhs.id == rhs.id && samePosition(lhs, rhs) && lhs.audience == rhs.audience
            && lhs.isDraft == rhs.isDraft
            && lhs.hasAttachedBubble == rhs.hasAttachedBubble
            && lhs.legacyBubbleMemberIDs == rhs.legacyBubbleMemberIDs
            && (lhs.inlineBubbles ?? []) == (rhs.inlineBubbles ?? [])
            && lhs.placeName == rhs.placeName && lhs.title == rhs.title && lhs.caption == rhs.caption
            && lhs.createdAt == rhs.createdAt && lhs.photos.map(\.id) == rhs.photos.map(\.id)
            && lhs.photos.map(\.isVideo) == rhs.photos.map(\.isVideo)
    }

    /// The editor uses local media IDs until upload, while the acknowledgement
    /// and a hydrated row can use server IDs. The API also trims surrounding
    /// whitespace and stores creation time at millisecond precision.
    func samePublicationContent(_ lhs: MapEditablePostRecord, _ rhs: MapEditablePostRecord) -> Bool {
        func media(_ row: MapEditablePostRecord) -> [UUID] { row.photos.map { uploadedMedia[$0.id]?.id ?? $0.id } }
        func text(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        return lhs.id == rhs.id && Self.samePosition(lhs, rhs) && lhs.audience == rhs.audience
            && lhs.hasAttachedBubble == rhs.hasAttachedBubble && text(lhs.placeName) == text(rhs.placeName)
            && lhs.legacyBubbleMemberIDs == rhs.legacyBubbleMemberIDs
            && (lhs.inlineBubbles ?? []) == (rhs.inlineBubbles ?? [])
            && (lhs.inlineBubbles?.isEmpty != false || lhs.caption == rhs.caption)
            && text(lhs.title ?? "") == text(rhs.title ?? "")
            && text(lhs.caption) == text(rhs.caption) && abs(lhs.createdAt.timeIntervalSince(rhs.createdAt)) < 0.002
            && media(lhs) == media(rhs) && lhs.photos.map(\.isVideo) == rhs.photos.map(\.isVideo)
    }

    /// Prefer a location-only batch for all existing spatial changes. An
    /// unsaved private caption/photo remains desired and is sent *after* the
    /// location receipt. No model fields from a published Post go on the wire.
    mutating func freezeNext(available: [MapEditablePostRecord], changed: [MapEditablePostRecord],
                             supportsSpatial: Bool) throws {
        let moved = changed.filter { desired in
            acknowledged[desired.id].map { !Self.samePosition(desired, $0.record) } == true
        }
        let spatialOnlyLocations = Set(acknowledged.values.filter { $0.record.isPlacementOnly }.map { $0.record.locationID })
        let needsSpatial = moved.contains { desired in
            desired.isPlacementOnly || acknowledged[desired.id]?.record.isPlacementOnly == true
                || spatialOnlyLocations.contains(desired.locationID)
                || acknowledged[desired.id].map { spatialOnlyLocations.contains($0.record.locationID) } == true
        }
        var spatial = !moved.isEmpty && (supportsSpatial || needsSpatial)
        var records = spatial ? moved : changed
        if spatial && !supportsSpatial {
            // An older server can still save unrelated private writing. Never
            // split a spatial group or send one of its rows to the old route.
            var reserved = Set(moved.map(\.locationID))
            reserved.formUnion(moved.compactMap { acknowledged[$0.id]?.record.locationID })
            let independent = changed.filter { row in
                !row.isPlacementOnly && !spatialOnlyLocations.contains(row.locationID)
                    && !reserved.contains(row.locationID)
                    && acknowledged[row.id].map { !$0.record.isPlacementOnly && !reserved.contains($0.record.locationID) } != false
            }
            guard !independent.isEmpty else {
                throw BackendClientError.message("The layout stays on this phone until the server supports Post location organizing.")
            }
            spatial = false
            records = independent
        }
        let dirty = Set(records.map(\.id))
        var groups = sourceGroups(for: dirty, includingLegacySpatial: spatial)
        let required = Set(groups.flatMap(\.postIds))
        guard required.isSubset(of: pendingWholeGroupRecordIDs.union(moved.map(\.id))),
              required.isSubset(of: Set(available.map(\.id))) else {
            throw BackendClientError.http(status: 409, message: "Place membership changed.", code: "edit_conflict")
        }
        records += available.filter { required.contains($0.id) && !dirty.contains($0.id) }
        let firstIssue = spatial ? nil : records.lazy.compactMap(PrivatePostTextIssue.issue(in:)).first
        if records.count > 100 || firstIssue != nil {
            let independentWriting = !spatial && groups.isEmpty && records.allSatisfy { row in
                acknowledged[row.id].map { Self.samePosition(row, $0.record) } ?? true
            }
            if independentWriting {
                // Content-only edits do not move the pin, so even siblings are
                // independent. A pasted long note must not strand other Posts.
                records = Array(records.lazy.filter { PrivatePostTextIssue.issue(in: $0) == nil }.prefix(100))
            } else {
                records = connectedBatch(from: records, validatesText: !spatial)
            }
            if records.isEmpty, let firstIssue { throw firstIssue }
            guard !records.isEmpty else {
                throw BackendClientError.message("This connected move exceeds 100 Posts. It stays on this phone; no group was partially moved.")
            }
            let selectedIDs = Set(records.map(\.id))
            groups = groups.filter { Set($0.postIds).isSubset(of: selectedIDs) }
        }
        let revisions = Dictionary(uniqueKeysWithValues: records.compactMap { record in
            acknowledged[record.id].map { (record.id, $0.revision) }
        })
        var spatialPosts: [BackendPostSpatialEdit]?
        if spatial {
            // The acknowledged content is the state after *this* mutation;
            // concurrently edited private fields remain a later local intent.
            records = try records.map { desired in
                guard var frozen = acknowledged[desired.id]?.record else {
                    throw BackendClientError.message("Waiting for the original Post to finish saving.")
                }
                frozen.latitude = desired.latitude
                frozen.longitude = desired.longitude
                frozen.locationID = desired.locationID
                return frozen
            }
            spatialPosts = records.map { record in .init(id: record.id, expectedRevision: revisions[record.id]!,
                location: .init(latitude: record.latitude, longitude: record.longitude), locationId: record.locationID) }
        } else {
            guard records.allSatisfy({ !$0.isPlacementOnly && acknowledged[$0.id]?.record.isPlacementOnly != true }) else {
                throw BackendClientError.http(status: 409, message: "This Post allows only location changes.", code: "edit_conflict")
            }
            // Legacy private creates may not join an existing public-only
            // identity. Create the never-published row privately under a fresh
            // identity, then join its actual destination through spatial CAS.
            records = records.map { record in
                guard acknowledged[record.id] == nil, spatialOnlyLocations.contains(record.locationID) else { return record }
                var staged = record
                staged.locationID = UUID()
                return staged
            }
        }
        inFlight = .init(id: UUID(), records: records, expectedRevisions: revisions, expectedSourceGroups: groups,
                         posts: nil, spatialPosts: spatialPosts)
        pendingWholeGroupRecordIDs.subtract(records.map(\.id))
    }

    private func connectedBatch(from records: [MapEditablePostRecord], validatesText: Bool) -> [MapEditablePostRecord] {
        // Independent places can drain in successive requests. Treat all
        // rows connected by either their original or desired location as
        // indivisible, even across chained offline merges and splits.
        var locations: [UUID: [Int]] = [:]
        func places(_ row: MapEditablePostRecord) -> [UUID] {
            if let old = acknowledged[row.id]?.record.locationID, old != row.locationID { return [old, row.locationID] }
            return [row.locationID]
        }
        for (index, row) in records.enumerated() {
            for place in places(row) { locations[place, default: []].append(index) }
        }
        var visited = Set<Int>(), selected = Set<Int>()
        for index in records.indices where !visited.contains(index) {
            var component = [index], cursor = 0
            visited.insert(index)
            while cursor < component.count {
                for place in places(records[component[cursor]]) {
                    for next in locations.removeValue(forKey: place) ?? [] where visited.insert(next).inserted {
                        component.append(next)
                    }
                }
                cursor += 1
            }
            if selected.count + component.count <= 100,
               !validatesText || component.allSatisfy({ PrivatePostTextIssue.issue(in: records[$0]) == nil }) {
                selected.formUnion(component)
            }
        }

        return records.enumerated().compactMap { selected.contains($0.offset) ? $0.element : nil }
    }

    mutating func acknowledge(_ mutation: Mutation, memories: [BackendMemory]) throws {
        let returned = Dictionary(memories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard returned.count == mutation.records.count,
              mutation.records.allSatisfy({ returned[$0.id]?.editRevision != nil }) else {
            throw BackendClientError.message("Your edit is saved locally. The server confirmation was incomplete; retry to confirm it safely.")
        }
        // A receipt replay can return a *later* server revision. Do not adopt
        // its revision as the base for still-pending local edits: that would
        // silently overwrite changes from another device on the next request.
        guard mutation.records.allSatisfy({ record in
            returned[record.id]?.editRevision == (mutation.expectedRevisions[record.id] ?? 0) + 1
        }) else {
            throw BackendClientError.http(status: 409,
                message: "This Post changed after your save. Your local edits are kept.", code: "edit_conflict")
        }
        if let posts = mutation.posts, !posts.allSatisfy({ sent in
            guard let title = sent.title else { return true } // Legacy frozen request.
            return PostCaption.visibleText(returned[sent.id]?.title) == PostCaption.visibleText(title)
        }) {
            throw BackendClientError.message("Your title is saved on this phone, but hasn't been confirmed by the server.")
        }
        if let posts = mutation.posts, !posts.allSatisfy({ sent in
            guard let ids = sent.legacyBubbleMemberIds else { return true }
            return returned[sent.id]?.cluster?.id == sent.id && returned[sent.id]?.cluster?.members.map(\.id) == ids
        }) {
            throw BackendClientError.message("Your original Bubble changes are saved locally, but haven't been confirmed.")
        }
        if let posts = mutation.posts, !posts.allSatisfy({ sent in
            guard let bubbles = sent.inlineBubbles else { return true }
            guard let saved = returned[sent.id] else { return false }
            return (saved.inlineBubbles ?? []) == bubbles && (bubbles.isEmpty || saved.caption == sent.caption)
        }) {
            throw BackendClientError.message("Your Bubble is saved on this phone, but hasn't been confirmed by the server.")
        }
        for record in mutation.records {
            acknowledged[record.id] = .init(record: record, revision: returned[record.id]!.editRevision!,
                hasServerLocationIdentity: returned[record.id]!.locationId != nil)
        }
        // The store's desired records are deliberately untouched: typing or a
        // group move made during the request must become the next revision.
        inFlight = nil
        conflict = nil
    }

    func sourceGroups(for changedIDs: Set<UUID>, includingLegacySpatial: Bool = false) -> [BackendPrivatePostSourceGroup] {
        // The spatial route keys an old nil-identity pin by its Post UUID
        // (COALESCE(post_location_id,id)); the legacy content route does not.
        func location(_ value: Acknowledgement) -> UUID? {
            value.hasServerLocationIdentity ? value.record.locationID : (includingLegacySpatial ? value.record.id : nil)
        }
        let touched = Set(pendingWholeGroupRecordIDs.intersection(changedIDs).compactMap {
            acknowledged[$0].flatMap(location)
        })
        return touched.sorted(by: { $0.uuidString < $1.uuidString }).map { locationID in
            .init(locationId: locationID, postIds: acknowledged.values.filter {
                location($0) == locationID
            }.map { $0.record.id }.sorted(by: { $0.uuidString < $1.uuidString }))
        }
    }
}

nonisolated struct PrivateMapPostEditorDiskState: Codable, Sendable {
    let formatVersion: Int
    let namespace: String
    var records: [MapEditablePostRecord]
    let preferredRecordIDs: [UUID: UUID]
    var queue: PrivateMapPostSyncQueue
    var unsettledLocationIDs: Set<UUID> = []
    /// Device-only owner folder labels; older state files have no such metadata.
    var notebookCollections: [UUID: NotebookCollectionMetadata]? = nil

    func write(to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}

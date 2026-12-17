import SwiftUI

/// A single, already-authorized memory, not a place aggregate. When constructed
/// for a reader, `record` must come from that reader's scoped response.
@MainActor
struct MapPostInlineMember: Identifiable {
    let id: UUID
    let title: String
    let category: POICategory
    let ownerOnly: Bool
    let record: UserMapRecord

    /// Project only this authorized member, never look up an entire place's history.
    var pickerEntry: ProfileATrialEntry? {
        guard case let .poi(place) = record.kind, let visit = place.checkIns.first(where: { $0.id == id }) else { return nil }
        return .init(id: id.uuidString, kind: .visit, title: title, subtitle: visit.comment ?? place.poi.category.displayName,
                     date: record.timestamp, coordinate: record.coordinate, placeID: place.id.uuidString,
                     thumbnailURL: ProfileATrialSource.poster(visit.media), isPrivate: ownerOnly,
                     checkIn: visit, poi: place)
    }

    /// Owner picker only. A check-in row is one specific visit; selecting it
    /// must not silently include the rest of this person's history at the POI.
    static func ownItems(snapshot: MyMapArchiveStore.Snapshot, owner: UUID, excluding parent: UUID,
                         confirmed: Set<UUID>?) -> [Self] {
        var seen = Set<UUID>()
        func include(_ id: UUID) -> Bool {
            id != parent && (confirmed?.contains(id) ?? true) && seen.insert(id).inserted
        }
        var output: [Self] = []
        for place in snapshot.pois {
            for visit in place.checkIns where visit.userId == owner && include(visit.id) {
                let selected = RatedPOI(poi: place.poi, media: visit.media, checkIns: [visit], comments: [],
                    endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
                    tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
                output.append(.init(id: visit.id, title: place.poi.name, category: place.poi.category,
                    ownerOnly: visit.ownerOnly != false,
                    record: .init(id: visit.id, timestamp: visit.activityDate, kind: .poi(selected))))
            }
        }
        for post in snapshot.reels where post.userId == owner && include(post.id) {
            output.append(.init(id: post.id, title: RealPost.titleLine(in: post.message) ?? post.locationName ?? "Post",
                category: .other, ownerOnly: post.visibility == .privateOnly,
                record: .init(id: post.id, timestamp: post.activityDate, kind: .reel(post))))
        }
        return output.sorted {
            $0.record.timestamp == $1.record.timestamp ? $0.id.uuidString < $1.id.uuidString
                : $0.record.timestamp > $1.record.timestamp
        }
    }
}


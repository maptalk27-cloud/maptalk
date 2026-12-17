import CoreLocation
import Foundation

/// One read-only projection of the *permitted* archive. Callers decide whose
/// entries are visible; a list section is never a map-layer or visibility rule.
struct ProfileATrialMapIndex {
    struct Pin: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let representative: ProfileATrialEntry
        let members: [ProfileATrialEntry]
        let memories: [ProfileATrialEntry]
        let isSaved: Bool
        let showsPrivateCheckInBadge: Bool
        let latestOwnerSharedVisit: Date?
        func hasRecentOwnerSharedVisit(asOf now: Date = .now) -> Bool {
            latestOwnerSharedVisit.map { StoryReadKeys.isFresh($0, asOf: now) } ?? false
        }
        var memoryCount: Int { memories.count }
        var kind: ProfileATrialKind { representative.kind }

        /// A map pin answers "what did I record here?" from its already-filtered
        /// archive rows. The POI on a row can still carry public place summaries;
        /// only its landmark identity and that row's exact check-in are inputs.
        func ownerVisitHistory(ownerID: UUID) -> RatedPOI? {
            var seenVisits = Set<UUID>(), seenMedia = Set<UUID>()
            var visits: [RatedPOI.CheckIn] = []
            var landmark: POI?
            for row in members {
                guard row.kind == .visit, !row.isGuestProjection, row.recordedRoad == nil,
                      let visit = row.checkIn, visit.userId == ownerID, let poi = row.poi?.poi,
                      seenVisits.insert(visit.id).inserted else { continue }
                if landmark == nil {
                    // Legacy local aliases can share a pin with the server's
                    // canonical place. Use its ID to match hydrated media.
                    let canonical = id.hasPrefix("poi:") ? UUID(uuidString: String(id.dropFirst(4))) : nil
                    landmark = POI(id: canonical ?? row.placeID.flatMap(UUID.init(uuidString:)) ?? poi.id,
                                   name: poi.name, coordinate: poi.coordinate,
                                   category: poi.category, directoryKind: poi.directoryKind)
                }
                visits.append(visit)
            }
            guard let landmark else { return nil }
            visits.sort {
                $0.activityDate == $1.activityDate ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate
            }
            var tagCounts: [VisitTag: Int] = [:]
            for visit in visits {
                if let tag = visit.tag { tagCounts[tag, default: 0] += 1 }
            }
            let tags: [RatedPOI.TagStat] = tagCounts.map { .init(tag: $0.key, count: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.tag.rawValue < rhs.tag.rawValue
                }
            var place = RatedPOI(poi: landmark, highlight: nil, secondary: nil,
                                 media: visits.flatMap(\.media).filter { seenMedia.insert($0.id).inserted },
                                 checkIns: visits, comments: [],
                                 endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
                                 tags: tags, isFavoritedByCurrentUser: isSaved, favoritesCount: 0)
            place.refreshEndorsementSummary()
            return place
        }
    }

    let pins: [Pin]
    let roads: [RecordedRoad]
    let roadEntries: [UUID: ProfileATrialEntry]
    private let pinIndexByEntry: [String:Int]
    /// List order and filters belong to the grid. Content and placement belong to the live map.
    func ownerPostTimeline(_ rows: [ProfileATrialEntry], owner: UUID) -> [ProfileATrialEntry] {
        var current: [String: ProfileATrialEntry] = [:]
        for pin in pins where pin.kind == .post {
            for row in pin.memories where !row.isGuestProjection && row.post?.userId == owner {
                current[row.id] = row
            }
        }
        return rows.compactMap { current.removeValue(forKey: $0.id) }
    }

    func pin(for entryID: String) -> Pin? {
        guard let index = pinIndexByEntry[entryID] else { return nil }
        return pins[index]
    }

    /// Resolve a selected logical place after an edit/filter update, even
    /// when the check-in that used to represent it was removed.
    func pin(id: String) -> Pin? {
        var low = pins.startIndex, high = pins.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if pins[mid].id < id { low = mid + 1 } else { high = mid }
        }
        return low < pins.endIndex && pins[low].id == id ? pins[low] : nil
    }

    init(entries: [ProfileATrialEntry], privateOnlyOwnerPlaceIDs: Set<UUID> = [], roadOwnerID: UUID? = nil) {
        // A route is a line, not a landmark at its midpoint. Only the owner's
        // map opts into routes; a guest never inherits these archive rows.
        var lines: [RecordedRoad] = [], rows: [UUID: ProfileATrialEntry] = [:]
        if let roadOwnerID {
            for entry in entries where entry.kind == .visit && !entry.isGuestProjection {
                guard let road = entry.recordedRoad, road.ownerID == roadOwnerID,
                      road.coordinates.count >= 2, rows[road.id] == nil else { continue }
                rows[road.id] = entry
                lines.append(road)
            }
        }
        roads = lines
        roadEntries = rows
        var seen = Set<String>()
        let located = entries.filter { entry in
            guard entry.recordedRoad == nil, let c = entry.coordinate, c.latitude.isFinite, c.longitude.isFinite,
                  CLLocationCoordinate2DIsValid(c) else { return false }
            return seen.insert(entry.id).inserted
        }
        var buckets: [String:[ProfileATrialEntry]] = [:]
        var aliases: [String:String] = [:]
        for e in located where e.kind == .visit {
            if let original = e.poi?.poi.id, let canonical = Self.id(e.placeID) {
                aliases[original.uuidString.lowercased()] = canonical
            }
        }
        // Process known landmarks before anonymous visits and then bookmarks.
        // A newly added bookmark therefore never moves or renames a known pin.
        func rank(_ e: ProfileATrialEntry) -> Int {
            e.kind == .visit ? (Self.id(e.placeID) != nil ? 0 : 1) : (e.kind == .saved ? 2 : 3)
        }
        var candidates: [NameBand:[(key:String, coordinate:CLLocationCoordinate2D)]] = [:]
        for entry in located.sorted(by: { a,b in
            let l = rank(a), r = rank(b)
            return l == r ? a.id < b.id : l < r
        }) {
            guard let coordinate = entry.coordinate else { continue }
            let key: String
            if entry.kind == .post {
                // A custom Post group is not a directory POI even at the same
                // coordinates. Use the app's existing location ID / exact legacy key.
                if let post = entry.post, let place = PostPlaceGrouping.placeKey(for: post) {
                    key = "post:" + post.userId.uuidString.lowercased() + ":" + place
                } else { key = "post-entry:" + entry.id }
            } else {
                let place = Self.id(entry.placeID).map { aliases[$0] ?? $0 }
                let known = place.map { "poi:" + $0 }
                let band = NameBand(entry.title, coordinate.latitude)
                if let known, buckets[known] != nil || entry.kind == .visit {
                    key = known
                } else {
                    // Some old bookmarks have only a local POI identifier. A
                    // name alone (chain) or location alone (mall) is not enough.
                    let matches: Set<String> = band.name.isEmpty ? [] : Set((-1...1).flatMap { offset in
                        candidates[band.offset(offset),default:[]].compactMap { candidate -> String? in
                            let near = CLLocation(latitude: coordinate.latitude,longitude: coordinate.longitude)
                                .distance(from: CLLocation(latitude: candidate.coordinate.latitude,
                                                           longitude: candidate.coordinate.longitude)) <= 8
                            return near ? candidate.key : nil
                        }
                    })
                    key = (matches.count == 1 ? matches.first : nil) ?? known ?? ("poi-entry:" + entry.id)
                }
                if buckets[key] == nil { candidates[band,default:[]].append((key,coordinate)) }
            }
            buckets[key,default:[]].append(entry)
        }
        pins = buckets.compactMap { key, items -> Pin? in
            let members = items.sorted { lhs,rhs in
                if (lhs.kind == .saved) != (rhs.kind == .saved) { return rhs.kind == .saved }
                return lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
            }
            guard let first = members.first, let coordinate = first.coordinate else { return nil }
            // A newer bookmark or private visit must not relight an old publication.
            let sharedVisit = members.lazy.compactMap { entry -> Date? in
                guard entry.kind == .visit, !entry.isPrivate, !entry.isGuestProjection else { return nil }
                return entry.checkIn?.activityDate
            }.max()
            // Filtering the map must not turn a mixed-public/private place into a
            // private place. The proof comes from the owner's *unfiltered* archive.
            let privateVisits = first.kind == .visit && !first.isGuestProjection
                && first.placeID.flatMap(UUID.init(uuidString:)).map(privateOnlyOwnerPlaceIDs.contains) == true
                && members.allSatisfy { $0.kind != .visit || (!$0.isGuestProjection && $0.checkIn?.ownerOnly == true) }
            return Pin(id:key, coordinate:coordinate, representative:first, members:members,
                       memories:members.filter { $0.kind != .saved }, isSaved:members.contains { $0.kind == .saved },
                       showsPrivateCheckInBadge: privateVisits,
                       latestOwnerSharedVisit: sharedVisit)
        }.sorted { $0.id < $1.id }
        var lookup: [String:Int] = [:]
        for (i,pin) in pins.enumerated() { for e in pin.members { lookup[e.id] = i } }
        pinIndexByEntry = lookup
    }
    private static func id(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in:.whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s.lowercased()
    }

    /// Latitude bands of ~11 m are only a candidate index. Actual distance
    /// and exact normalized name decide a fallback match, across band edges too.
    private struct NameBand: Hashable {
        let name:String
        var band:Int
        init(_ title:String,_ latitude:Double) {
            name = title.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],
                                 locale:Locale(identifier:"en_US_POSIX"))
                .split(whereSeparator:\.isWhitespace).joined(separator:" ")
            band = Int(floor(latitude * 10_000))
        }
        func offset(_ delta:Int)->Self { var copy=self; copy.band += delta; return copy }
    }
}

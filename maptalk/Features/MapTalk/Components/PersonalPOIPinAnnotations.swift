import MapKit
import SwiftUI

/// A pinned place has one representation whether its visits are recent,
/// historical, or absent from the feed.
@MainActor
struct HomeMapPersonalPOILayer {
    let store: PersonalPOIPinStore?
    var canonicalID: (UUID) -> UUID

    var pins: [PersonalPOIPin] { store?.orderedPins ?? [] }

    func selectedPinID(for selection: UUID?) -> UUID? {
        guard let selection, let pins = store?.pins, !pins.isEmpty else { return nil }
        return pinID(for: selection, in: pins)
    }

    private func pinID(for id: UUID, in pins: [UUID: PersonalPOIPin]) -> UUID? {
        if pins[id] != nil { return id }
        let canonical = canonicalID(id)
        return pins[canonical] == nil ? nil : canonical
    }

    /// Partition the two existing public layers once. The personal icon replaces the
    /// artwork, not the public activity; no archive query or additional refresh clock.
    func project(recent: [RatedPOI], historical: [MapTalkFriendFootprint],
                 isUnseen: (RatedPOI) -> Bool) -> HomePinProjection {
        guard let pins = store?.pins, !pins.isEmpty else {
            return .init(recent: recent, historical: historical, activity: [:])
        }
        var recentPeople = [UUID: Set<UUID>]()
        var unread = Set<UUID>()
        let unpinnedRecent = recent.filter { place in
            guard let id = pinID(for: place.id, in: pins) else { return true }
            recentPeople[id, default: []].formUnion(place.checkIns.lazy.map(\.userId))
            if isUnseen(place) { unread.insert(id) }
            return false
        }
        var pastPeople = [UUID: Set<UUID>]()
        let unpinnedHistory = historical.filter { footprint in
            guard let id = pinID(for: footprint.ratedPOI.id, in: pins) else { return true }
            if recentPeople[id] == nil {
                pastPeople[id, default: []].formUnion(footprint.friendIDs)
            }
            return false
        }
        var activity = pastPeople.mapValues { HomePinActivity.history(people: $0.count) }
        for (id, people) in recentPeople {
            activity[id] = .recent(unseen: unread.contains(id), people: people.count)
        }
        return .init(recent: unpinnedRecent, historical: unpinnedHistory, activity: activity)
    }

    func unpinned<T>(_ values: [T], id: KeyPath<T, UUID>) -> [T] {
        guard let byID = store?.pins, !byID.isEmpty else { return values }
        return values.filter { pinID(for: $0[keyPath: id], in: byID) == nil }
    }
}

struct HomePinProjection {
    let recent: [RatedPOI]
    let historical: [MapTalkFriendFootprint]
    let activity: [UUID: HomePinActivity]
    func activity(for id: UUID) -> HomePinActivity { activity[id] ?? .quiet }

    func showsOwnerLock(for id: UUID, privateOnlyPlaces: Set<UUID>) -> Bool {
        activity[id] == nil && privateOnlyPlaces.contains(id)
    }
}

enum HomePinActivity: Equatable {
    case recent(unseen: Bool, people: Int)
    case history(people: Int)
    case quiet

    // Only selection changes a pin's size. Reuse the existing large POI geometry.
    func metrics(isSelected: Bool) -> HomePOIMarkerMetrics {
        .recent(isSelected: isSelected)
    }

    func glyphSize(isSelected: Bool) -> CGFloat {
        // Scale the emoji itself, not the transparent annotation frame.
        (metrics(isSelected: isSelected).bodySize * 0.82).rounded()
    }

    var showsActivityGlow: Bool {
        if case .recent = self { return true }
        return false
    }

    var people: Int {
        switch self {
        case .recent(_, let count), .history(let count): count
        case .quiet: 0
        }
    }

    var badgeText: String? {
        switch self {
        case .history(let count): HomePOIMarkerMetrics.footprint(isExpanded: true, isSelected: false).peopleBadge(count)
        case .recent(_, let count): HomePOIMarkerMetrics.recent(isSelected: false).peopleBadge(count)
        case .quiet: nil
        }
    }

    var accessibilityValue: String {
        let detail: String
        switch self {
        case .recent(true, _): detail = ", new check-in"
        case .recent(false, _): detail = ", recent check-in, seen"
        case .history: detail = ", past check-ins"
        case .quiet: detail = ""
        }
        return "Pinned on your map" + detail + (people > 1 ? ", \(people) people" : "")
    }
}

/// Informational only: it neither changes the marker's size nor takes its taps.
struct POIPrivateMapBadge: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.black.opacity(0.78))
            .frame(width: 15, height: 15)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.20), radius: 1, y: 0.5)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PersonalPOIPinMarker: View {
    let icon: String
    let isSelected: Bool
    var activity: HomePinActivity = .quiet

    var body: some View {
        let metrics = activity.metrics(isSelected: isSelected)
        let glyph = PersonalPOIPinGlyph(icon: icon, size: activity.glyphSize(isSelected: isSelected))
        Group {
            if activity.showsActivityGlow {
                // Apply both shadows to the glyph's ink, never the frame or the visitor badge.
                glyph
                    .shadow(color: Theme.unreadRingColor.opacity(0.95), radius: 1.3, x: 0, y: 0)
                    .shadow(color: Theme.unreadRingColor.opacity(0.7), radius: 2.8, x: 0, y: 0)
            } else {
                glyph
            }
        }
        .frame(width: metrics.bodySize, height: metrics.bodySize)
        .overlay(alignment: .bottomTrailing) {
            if let badge = activity.badgeText {
                Text(verbatim: badge)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 2)
                    .frame(minWidth: 15, minHeight: 15)
                    .background(.black.opacity(0.82), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white, lineWidth: 1) }
            }
        }
        .frame(width: metrics.ringSize, height: metrics.ringSize)
    }
}

struct PersonalPOIPinAnnotations: MapContent {
    let pins: [PersonalPOIPin]
    let selection: UUID?
    let projection: HomePinProjection
    let privateOnlyPlaces: Set<UUID>
    let namespace: Namespace.ID
    let onTap: (PersonalPOIPin) -> Void

    var body: some MapContent {
        ForEach(pins) { pin in
            let activity = projection.activity(for: pin.id)
            let locked = projection.showsOwnerLock(for: pin.id, privateOnlyPlaces: privateOnlyPlaces)
            Annotation("", coordinate: pin.coordinate) {
                Button { onTap(pin) } label: {
                    PersonalPOIPinMarker(icon: pin.icon, isSelected: selection == pin.id, activity: activity)
                        .overlay(alignment: .bottomLeading) { if locked { POIPrivateMapBadge() } }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pin.name)
                .accessibilityValue(activity.accessibilityValue + (locked ? ", private check-ins" : ""))
                .accessibilityHint("Open place history")
                .accessibilityIdentifier("maptalk.marker.personal-poi.\(pin.id.uuidString)")
                .modifier(MapTalkPOITransitionSource(id: .place(pin.id), namespace: namespace))
            }
        }
    }

}

/// Owner-local fallback only; never supply this projection to the public loader.
struct PersonalPinLocalHistory<Content: View>: View {
    let pin: PersonalPOIPin
    let ownerID: UUID
    @ObservedObject var archive: MyMapArchiveStore
    let canonicalID: (UUID) -> UUID
    @ViewBuilder let content: (RatedPOI) -> Content

    var body: some View {
        if let place = pin.ownerHistory(ownerID: ownerID, archiveOwnerID: archive.currentUserID,
                                        places: archive.privatePOIs, canonicalID: canonicalID) {
            content(place)
        }
    }
}

extension PersonalPOIPin {
    func ownerHistory(ownerID: UUID, archiveOwnerID: UUID, places: [RatedPOI],
                      canonicalID: (UUID) -> UUID) -> RatedPOI? {
        guard archiveOwnerID == ownerID else { return nil }
        let placeID = canonicalID(id)
        // Prefer a canonical record while a provisional offline entry is remapped.
        var seen = Set<UUID>()
        var visits: [RatedPOI.CheckIn] = []
        func append(_ place: RatedPOI) {
            for visit in place.checkIns where visit.userId == ownerID && seen.insert(visit.id).inserted {
                visits.append(visit)
            }
        }
        if let canonical = places.first(where: { $0.id == placeID }) { append(canonical) }
        for alias in places where alias.id != placeID && canonicalID(alias.id) == placeID { append(alias) }
        let landmark = POI(id: placeID, name: name, coordinate: coordinate, category: category, directoryKind: directoryKind)
        var place = RatedPOI(poi: landmark, highlight: nil, secondary: nil, media: [],
                             checkIns: visits, comments: [],
                             endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
                             tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
        place.refreshEndorsementSummary()
        return place
    }
}

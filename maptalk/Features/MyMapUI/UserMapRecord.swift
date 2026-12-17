import MapKit
import SwiftUI

/// A single record collection rendered as either a chronological list or a map.
@MainActor
struct UserMapRecord: Identifiable {
    enum Kind {
        case poi(RatedPOI)
        case reel(RealPost)
        case journey(JourneyPost)
    }

    let id: UUID
    let timestamp: Date
    let kind: Kind

    var title: String {
        switch kind {
        case let .poi(poi):
            return poi.poi.name
        case let .reel(reel):
            return reel.message?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Reel"
        case let .journey(journey):
            return journey.title
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch kind {
        case let .poi(poi): return poi.poi.coordinate
        case let .reel(reel): return reel.center
        case let .journey(journey): return journey.coordinate
        }
    }

    var isMapExperienceItem: Bool {
        switch kind {
        case .poi, .reel: true
        case .journey: false
        }
    }

    /// A date filter selects visits, not a place's most recent timestamp.
    /// Keep the landmark identity so map pins remain grouped by place.
    func filteringDates(_ includes: (Date) -> Bool) -> UserMapRecord? {
        guard case let .poi(place) = kind else { return includes(timestamp) ? self : nil }
        let visits = place.checkIns.filter { includes($0.activityDate) }
        guard let latest = visits.map(\.activityDate).max() else { return nil }
        guard visits.count != place.checkIns.count else { return self }
        var filtered = place
        filtered.checkIns = visits
        filtered.media = visits.flatMap(\.media)
        filtered.tags = Dictionary(grouping: visits.compactMap(\.tag), by: { $0 })
            .map { .init(tag: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
        filtered.endorsements = .init(
            hype: visits.filter { $0.endorsement == .hype }.count,
            solid: visits.filter { $0.endorsement == .solid }.count,
            meh: visits.filter { $0.endorsement == .meh }.count,
            questionable: visits.filter { $0.endorsement == .questionable }.count)
        return UserMapRecord(id: id, timestamp: latest, kind: .poi(filtered))
    }

    func publicationStatus(in pending: [UUID: PendingPublicationStatus]) -> PendingPublicationStatus? {
        pendingPublication(in: pending)?.status
    }

    func pendingPublication(in pending: [UUID: PendingPublicationStatus]) -> (id: UUID, status: PendingPublicationStatus)? {
        let ids: [UUID]
        switch kind {
        case let .reel(reel): ids = [reel.id]
        case let .poi(rated): ids = rated.checkIns.map(\.id)
        case .journey: ids = []
        }
        let entries = ids.compactMap { id in pending[id].map { (id: id, status: $0) } }
        // A grouped place must still expose a failed visit even when another
        // visit is uploading successfully.
        return entries.first { if case .failed = $0.status { return true }; return false }
            ?? entries.first { $0.status == .uploading || $0.status == .processing }
            ?? entries.first
    }

    var cityName: String {
        if let locationLabel,
           let city = UserMapCity.city(from: locationLabel) {
            return city
        }
        return UserMapCity.label(for: coordinate)
    }

    private var locationLabel: String? {
        switch kind {
        case let .poi(poi):
            return PreviewData.locationLabel(for: poi.poi.id)
        case let .reel(reel):
            return PreviewData.locationLabel(for: reel.id)
        case let .journey(journey):
            return journey.reels.lazy.compactMap { PreviewData.locationLabel(for: $0.id) }.first
                ?? journey.pois.lazy.compactMap { PreviewData.locationLabel(for: $0.poi.id) }.first
        }
    }

    static func make(
        reels: [RealPost],
        footprints: [UserMapViewModel.Footprint]
    ) -> [UserMapRecord] {
        let reelRecords = reels.map {
            UserMapRecord(id: $0.id, timestamp: $0.activityDate, kind: .reel($0))
        }
        let poiRecords = footprints.map {
            UserMapRecord(
                id: $0.id,
                timestamp: $0.latestVisit ?? .distantPast,
                kind: .poi($0.ratedPOI)
            )
        }
        return (reelRecords + poiRecords)
            .sorted { $0.timestamp > $1.timestamp }
    }
}

/// Presentation rows built only after the caller applies date/search filters.
/// POIs and private collections keep their existing identity and behavior.
@MainActor
struct UserMapRecordPlaceGroup: Identifiable {
    let id: String
    let records: [UserMapRecord]

    var representative: UserMapRecord { records[0] }

    /// One editable map pin per landmark, never per coordinate or display name.
    static func attachmentPins(_ records: [UserMapRecord], canonicalID: (UUID) -> UUID) -> [Self] {
        var order: [String] = [], members: [String: [UserMapRecord]] = [:], seen = Set<UUID>()
        for record in records where seen.insert(record.id).inserted {
            let key: String
            if case let .poi(place) = record.kind { key = "place:\(canonicalID(place.id))" }
            else { key = "record:\(record.id)" }
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(record)
        }
        return order.map { Self(id: $0, records: members[$0]!) }
    }

    static func make(_ records: [UserMapRecord], aggregatePosts: Bool = true) -> [Self] {
        var firstRecords: [UUID: UserMapRecord] = [:]
        for record in records where firstRecords[record.id] == nil {
            firstRecords[record.id] = record
        }
        let postGroups = aggregatePosts ? PostPlaceGrouping.groups(records.compactMap { record in
            if case let .reel(post) = record.kind { return post }
            return nil
        }, mode: .aggregate) : []
        var groupForPost: [UUID: PostPlaceGroup] = [:]
        for group in postGroups {
            for post in group.posts { groupForPost[post.id] = group }
        }

        var result: [Self] = []
        var seen = Set<String>()
        for record in records {
            if case .reel = record.kind, let group = groupForPost[record.id] {
                guard seen.insert(group.id).inserted else { continue }
                result.append(Self(id: group.id, records: group.posts.compactMap { firstRecords[$0.id] }))
            } else {
                let id = "record:\(record.id.uuidString)"
                guard seen.insert(id).inserted else { continue }
                result.append(Self(id: id, records: [record]))
            }
        }
        return result
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Preserve Button accessibility/disabled semantics, but require a real tap.
/// A plain List Button can otherwise activate on an unsupported-direction swipe.
struct ArchiveRecordButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .onTapGesture {
                if isEnabled { configuration.trigger() }
            }
            .accessibilityAction {
                if isEnabled { configuration.trigger() }
            }
    }
}

enum UserMapCity {
    static func city(from locationLabel: String) -> String? {
        let city = String(locationLabel.split(separator: ",", maxSplits: 1).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return city.isEmpty ? nil : city
    }

    static func label(for coordinate: CLLocationCoordinate2D) -> String {
        let candidates: [(String, CLLocationCoordinate2D)] = [
            ("Xi'an", .init(latitude: 34.341, longitude: 108.939)),
            ("Hangzhou", .init(latitude: 30.274, longitude: 120.155)),
            ("Suzhou", .init(latitude: 31.298, longitude: 120.583)),
            ("Seattle", .init(latitude: 47.6062, longitude: -122.3321))
        ]
        let current = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let nearest = candidates.min(by: {
            current.distance(from: CLLocation(latitude: $0.1.latitude, longitude: $0.1.longitude))
                < current.distance(from: CLLocation(latitude: $1.1.latitude, longitude: $1.1.longitude))
        }) else { return "Unknown location" }
        let distance = current.distance(from: CLLocation(latitude: nearest.1.latitude, longitude: nearest.1.longitude))
        return distance <= 50_000 ? nearest.0 : "Unknown location"
    }
}

struct MemoryThumbnail: View {
    let record: UserMapRecord
    let size: CGFloat
    let cornerRadius: CGFloat
    let showsKindBadge: Bool

    init(
        record: UserMapRecord,
        size: CGFloat,
        cornerRadius: CGFloat,
        showsKindBadge: Bool = true
    ) {
        self.record = record
        self.size = size
        self.cornerRadius = cornerRadius
        self.showsKindBadge = showsKindBadge
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            thumbnailContent
            if showsKindBadge, case .journey = record.kind {
                Image(systemName: "rectangle.stack.fill")
                    .font(.system(size: max(size * 0.16, 8), weight: .bold))
                    .foregroundStyle(.white)
                    .padding(max(size * 0.09, 4))
                    .background(Color.black.opacity(0.55), in: Circle())
                    .padding(max(size * 0.07, 3))
            }
            if showsKindBadge, case .reel = record.kind {
                Image(systemName: "play.fill")
                    .font(.system(size: max(size * 0.15, 8), weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(max(size * 0.1, 5))
                    .background(Color.black.opacity(0.48), in: Circle())
                    .padding(max(size * 0.07, 3))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        switch record.kind {
        case let .poi(rated):
            if let url = poiPreviewURL(for: rated) {
                MemoryRemoteImage(url: url, size: size)
            } else {
                Image(systemName: rated.poi.category.symbolName)
                    .font(.system(size: size * 0.3, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(colors: rated.poi.category.markerGradientColors, startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        case let .reel(reel):
            if let url = reelPreviewURL(for: reel) {
                MemoryRemoteImage(url: url, size: size)
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            }
        case let .journey(journey):
            JourneyMemoryThumbnail(journey: journey, size: size)
        }
    }

    private func poiPreviewURL(for rated: RatedPOI) -> URL? {
        rated.media.lazy.compactMap { media in
            switch media.kind {
            case let .photo(url): return url
            case let .video(_, poster): return poster
            }
        }.first ?? rated.checkIns.lazy.flatMap(\.media).compactMap { media in
            switch media.kind {
            case let .photo(url): return url
            case let .video(_, poster): return poster
            }
        }.first
    }

    private func reelPreviewURL(for reel: RealPost) -> URL? {
        reel.attachments.lazy.compactMap { attachment in
            switch attachment.kind {
            case let .photo(url): return url
            case let .video(_, poster): return poster
            case .emoji: return nil
            }
        }.first
    }
}

private struct MemoryRemoteImage: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        MapImage(url: url, thumbnailSize: CGSize(width: size, height: size)) { phase in
            switch phase {
            case let .success(image):
                image.resizable().scaledToFill()
            case .empty:
                Color(.tertiarySystemFill)
                    .overlay { ProgressView().controlSize(.mini) }
            default:
                Color(.tertiarySystemFill)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

struct JourneyMemoryThumbnail: View {
    let journey: JourneyPost
    let size: CGFloat

    var body: some View {
        if imageURLs.isEmpty {
            Image(systemName: "map")
                .font(.system(size: size * 0.3, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        } else if imageURLs.count == 1, let imageURL = imageURLs.first {
            MemoryRemoteImage(url: imageURL, size: size)
        } else {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 1), GridItem(.flexible(), spacing: 1)],
                spacing: 1
            ) {
                ForEach(0..<4, id: \.self) { index in
                    if let imageURL = imageURLs[safe: index] {
                        MemoryRemoteImage(url: imageURL, size: size)
                    } else {
                        Color(.tertiarySystemFill)
                    }
                }
            }
        }
    }

    private var imageURLs: [URL] {
        let reelURLs = journey.reels.flatMap { reel in
            reel.attachments.compactMap { attachment -> URL? in
                switch attachment.kind {
                case let .photo(url): return url
                case let .video(_, poster): return poster
                case .emoji: return nil
                }
            }
        }
        let poiURLs = journey.pois.flatMap { rated in
            rated.media.compactMap { media -> URL? in
                switch media.kind {
                case let .photo(url): return url
                case let .video(_, poster): return poster
                }
            }
        }
        return Array((reelURLs + poiURLs).prefix(4))
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

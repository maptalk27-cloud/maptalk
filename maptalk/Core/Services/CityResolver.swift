import Foundation
import MapKit
import Observation

/// One city per coordinate, never per post, business name or 50 km navigation region.
/// Views that don't read a city (notably the unfiltered map) don't subscribe.
@MainActor @Observable
final class CityResolver {
    typealias Lookup = @MainActor (CLLocationCoordinate2D) async -> PlaceRegion?
    static let shared = CityResolver()

    private(set) var regions: [String: PlaceRegion]
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var nextLookup = ContinuousClock.now
    @ObservationIgnored private var retryAfter: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var saving = false
    private let lookup: Lookup
    private let spacing: Duration
    private let defaults: UserDefaults?
    private let storageKey = "mapflick.regions.v2.\(PlaceRegion.locale.identifier)"

    init(spacing: Duration = .seconds(1), defaults: UserDefaults? = .standard, lookup: Lookup? = nil) {
        self.spacing = spacing
        self.defaults = defaults
        self.lookup = lookup ?? { coordinate in
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            request.preferredLocale = PlaceRegion.locale
            guard let item = try? await request.mapItems.first else { return nil }
            return PlaceRegion(item: item)
        }
        regions = defaults?.data(forKey: storageKey).flatMap {
            try? PropertyListDecoder().decode([String: PlaceRegion].self, from: $0)
        } ?? [:]
    }

    nonisolated static func key(_ point: CLLocationCoordinate2D) -> String {
        guard CLLocationCoordinate2DIsValid(point) else { return "" }
        return "region:\(Int64((point.latitude * 1_000_000).rounded())):\(Int64((point.longitude * 1_000_000).rounded()))"
    }

    func name(at point: CLLocationCoordinate2D?) -> String? {
        guard let point else { return nil }
        let key = Self.key(point)
        return regions[key]?.label
    }

    /// At most one historical request in flight; stop on account or scene change.
    func fill(_ points: [CLLocationCoordinate2D]) async {
        var seen = Set<String>()
        for point in points {
            if Task.isCancelled { return }
            let key = Self.key(point)
            guard seen.insert(key).inserted, regions[key] == nil else { continue }
            await resolve(point).value
        }
    }

    @discardableResult
    func resolve(_ point: CLLocationCoordinate2D, hint: PlaceRegion? = nil) -> Task<Void, Never> {
        let key = Self.key(point)
        guard !key.isEmpty, regions[key] == nil else { return Task {} }
        if let hint {
            store(hint, for: key)
            return Task {}
        }
        if let request = pending[key] { return request }
        if let retry = retryAfter[key], retry > .now { return Task {} }
        let previous = tail
        let request = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { pending[key] = nil }
            if nextLookup > .now { try? await Task.sleep(until: nextLookup, clock: .continuous) }
            guard regions[key] == nil else { return }
            nextLookup = .now.advanced(by: spacing)
            let city = await lookup(point)
            guard regions[key] == nil else { return }
            if let city {
                store(city, for: key)
            } else {
                retryAfter[key] = .now.advanced(by: .seconds(60))
            }
        }
        pending[key] = request
        tail = request
        return request
    }

    private func store(_ city: PlaceRegion, for key: String) {
        retryAfter[key] = nil
        regions[key] = city
        guard let defaults, !saving else { return }
        saving = true
        Task { [storageKey] in
            defer { saving = false }
            while true {
                try? await Task.sleep(for: .seconds(3))
                let snapshot = regions
                await Task.detached(priority: .utility) {
                    if let data = try? PropertyListEncoder().encode(snapshot) {
                        defaults.set(data, forKey: storageKey)
                    }
                }.value
                // Entries are only inserted. Coalesce lookups that finished during the write.
                if snapshot.count == regions.count { return }
            }
        }
    }
}

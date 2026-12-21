import MapKit

/// Geographic levels, not a formatted postal address. Missing levels are skipped.
nonisolated struct PlaceRegion: Codable, Equatable, Sendable {
    let countryCode: String?
    let state: String?
    let city: String?

    static let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")

    var country: String? {
        countryCode.flatMap { Self.locale.localizedString(forRegionCode: $0) }
    }

    var label: String {
        let parts = [city, state].compactMap { $0 }
        return parts.isEmpty ? country ?? "" : (city == state ? parts[0] : parts.joined(separator: ", "))
    }

    init(countryCode: String?, state: String?, city: String?) {
        self.countryCode = countryCode
        self.state = state
        self.city = city
    }

    init?(item: MKMapItem) {
        // MapKit's formatted cityWithContext may include a bay or lake.
        // Read the individual administrative fields instead of splitting it.
        let placemark = item.placemark
        let country = placemark.isoCountryCode
        let state = placemark.administrativeArea
        let city = placemark.locality
        guard country != nil || state != nil || city != nil else { return nil }
        self.init(countryCode: country, state: state, city: city)
    }
}

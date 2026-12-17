import CoreLocation
import Foundation
import Observation

/// Keeps a visited landmark on the owner's home map after nearby activity expires.
/// Only the place's display metadata is cached; visits, people and media stay in
/// their original archives and are never copied into friends' or public feeds.
struct PersonalPOIPin: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let latitude: Double
    let longitude: Double
    let category: POICategory
    let directoryKind: POIDirectoryKind?
    let icon: String

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var poi: POI { .init(id: id, name: name, coordinate: coordinate, category: category, directoryKind: directoryKind) }

    fileprivate init(place: POI, icon: String) {
        self.id = place.id
        self.name = place.name
        self.latitude = place.coordinate.latitude
        self.longitude = place.coordinate.longitude
        self.category = place.category
        self.directoryKind = place.directoryKind
        self.icon = icon
    }
}

@MainActor @Observable
final class PersonalPOIPinStore {
    // Persist the emoji ID, not the artwork or its position in the picker.
    static let gymIconID = "🏋️" // Keep the original stored value when the artwork changes.
    static let golfIconID = "⛳️"
    static let iconChoices: [(emoji: String, label: String)] = [
        ("⭐️", "Star"), ("🏠", "Home"), ("💼", "Work"), ("🏫", "School"),
        (gymIconID, "Gym"), (golfIconID, "Golf"), ("☕️", "Coffee"), ("🍜", "Food"), ("🛒", "Groceries"),
        ("❤️", "Favorite"), ("🌿", "Nature"), ("🌊", "Water"), ("📷", "Photography")
    ]
    static let icons = iconChoices.map(\.emoji)
    private(set) var pins: [UUID: PersonalPOIPin] = [:] {
        didSet {
            orderedPins = pins.values.sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }
    /// Stable order for map annotations, calculated on edits rather than gestures.
    private(set) var orderedPins: [PersonalPOIPin] = []
    let ownerID: UUID
    private let fileURL: URL
    private var shouldRetryRead = false

    enum PinError: Error { case notVisited, invalidIcon }

    init(ownerID: UUID, isDemo: Bool, storageRoot: URL? = nil) {
        self.ownerID = ownerID
        let root = storageRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = root.appendingPathComponent(isDemo ? "DemoAccounts" : "BackendAccounts", isDirectory: true)
            .appendingPathComponent(ownerID.uuidString, isDirectory: true)
            .appendingPathComponent("personal-poi-pins.json")
        do { try load() }
        catch { shouldRetryRead = true }
    }

    func icon(for placeID: UUID) -> String? { pins[placeID]?.icon }

    func canPin(_ placeID: UUID, in archive: [RatedPOI]) -> Bool {
        visitedPlace(placeID, in: archive) != nil
    }

    func setIcon(_ icon: String, for placeID: UUID, in archive: [RatedPOI]) throws {
        guard Self.icons.contains(icon) else { throw PinError.invalidIcon }
        guard let place = visitedPlace(placeID, in: archive) else { throw PinError.notVisited }
        try prepareToChange()
        let pin = PersonalPOIPin(place: place, icon: icon)
        guard pins[placeID] != pin else { return }
        var next = pins
        next[placeID] = pin
        try commit(next)
    }

    func remove(_ placeID: UUID) throws {
        try prepareToChange()
        guard pins[placeID] != nil else { return }
        var next = pins
        next.removeValue(forKey: placeID)
        try commit(next)
    }

    /// An offline check-in can have a temporary place ID. Never let a retry
    /// resurrect the alias or overwrite an existing pin at the canonical ID.
    func remap(from source: UUID, to destination: UUID) throws {
        guard source != destination else { return }
        try prepareToChange()
        guard let pin = pins[source] else { return }
        var next = pins
        next.removeValue(forKey: source)
        if next[destination] == nil {
            let canonical = POI(id: destination, name: pin.name, coordinate: pin.coordinate,
                                category: pin.category, directoryKind: pin.directoryKind)
            next[destination] = PersonalPOIPin(place: canonical, icon: pin.icon)
        }
        try commit(next)
    }

    func removeAll() throws {
        // Use even for an unreadable or newer file on confirmed account deletion.
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        pins = [:]
        shouldRetryRead = false
    }

    private func visitedPlace(_ placeID: UUID, in archive: [RatedPOI]) -> POI? {
        archive.first { place in
            place.id == placeID && CLLocationCoordinate2DIsValid(place.poi.coordinate)
                && place.checkIns.contains { $0.userId == ownerID }
        }?.poi
    }

    private func load() throws {
        do {
            let decoded = try JSONDecoder().decode([PersonalPOIPin].self, from: Data(contentsOf: fileURL))
            pins = decoded.reduce(into: [:]) { byID, pin in
                guard CLLocationCoordinate2DIsValid(pin.coordinate), Self.icons.contains(pin.icon) else { return }
                byID[pin.id] = pin
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            pins = [:]
        }
        shouldRetryRead = false
    }

    private func prepareToChange() throws {
        // In particular, don't replace a protected file that couldn't be read
        // during initialization with a fresh one-pin list.
        if shouldRetryRead { try load() }
    }

    private func commit(_ next: [UUID: PersonalPOIPin]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Array(next.values)).write(to: fileURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        pins = next
    }
}

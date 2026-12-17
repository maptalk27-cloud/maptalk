import MapKit
import SwiftUI

/// The owner map keeps layout only, never a second copy of the Post or its audience.
struct ProfilePostLayout: Codable {
    private var placements: [UUID: MapEditablePostPreviewStore.OwnerProfileSnapshot.Placement] = [:]
    private(set) var names: [UUID: String] = [:]

    #if DEBUG && targetEnvironment(simulator)
    // The media matrix deliberately puts all 29 samples on one pin. Spread
    // only the C map projection so both singletons and paged folders can be tried.
    static var comparison: Self {
        var layout = Self()
        func place(_ seeds: [Int], _ latitude: Double, _ longitude: Double, _ name: String? = nil) {
            let location = UUID()
            layout.names[location] = name
            for seed in seeds {
                let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", seed))!
                layout.placements[id] = .init(locationID: location, latitude: latitude, longitude: longitude)
            }
        }
        place([41031], 47.632, -122.36)
        place([41032], 47.653, -122.407)
        place([41033, 41021, 41022], 47.63, -122.292, "Capitol Hill")
        place([43501], 47.578, -122.410)
        place([43502, 43503, 43504, 43505], 47.565, -122.305, "Beacon Hill")
        place([41011], 47.668, -122.302)
        return layout
    }
    #endif

    static func load(from file: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            #if DEBUG && targetEnvironment(simulator)
            if MyMapLayoutComparisonPreview.isRequested { return .comparison }
            #endif
            return Self()
        }
    }

    func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // Compare two snapshots of the same filtered session. Never pin unrelated
    // Posts to stale coordinates or drop placements outside the current filter.
    mutating func accept(_ snapshot: MapEditablePostMapSnapshot, replacing previous: MapEditablePostMapSnapshot) {
        let originals = Dictionary(uniqueKeysWithValues: previous.records.map { ($0.id, $0) })
        for id in previous.recordIDs.subtracting(snapshot.recordIDs) { placements[id] = nil }
        for record in snapshot.records {
            if let old = originals[record.id], old.locationID == record.locationID,
               old.latitude == record.latitude, old.longitude == record.longitude { continue }
            placements[record.id] = .init(locationID: record.locationID,
                latitude: record.latitude, longitude: record.longitude)
        }
        for place in snapshot.places where place.count > 1 { names[place.id] = place.notebookCollectionTitle }
    }

    func applying(to entries: [ProfileATrialEntry]) -> [ProfileATrialEntry] {
        guard !placements.isEmpty else { return entries }
        return entries.map { entry in
            guard var post = entry.post, let placement = placements[post.id] else { return entry }
            var result = entry
            post.locationID = placement.locationID
            post.center = .init(latitude: placement.latitude, longitude: placement.longitude)
            result.coordinate = post.center
            result.post = post
            return result
        }
    }
}


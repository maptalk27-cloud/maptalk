import MapKit
import SwiftUI

/// Only the authorized, ordered pages cross this boundary. A local draft,
/// a frozen publication, and a live shared link must not borrow each other's
/// data source just to get the same map and return gesture.
struct PostBubbleReplayMap: View {
    let scope: MapJourneyScope
    let userProvider: (UUID) -> User?
    var loadPage: ((UUID) async -> Void)? = nil
    var failedPage: UUID? = nil
    var importPicker: (() -> AnyView)? = nil
    var removeOne: ((UUID) -> Void)? = nil
    var undoRemoval: (() -> Void)? = nil
    var removePlace: ((Set<UUID>) -> Void)? = nil

    var body: some View {
        let journey = scope.journey
        let entry = UserMapRecord(id: journey.id, timestamp: journey.createdAt, kind: .journey(journey))
        MyMapMapDestination(records: [entry], selectedRecord: entry,
            entryRegion: .init(center: journey.coordinate, latitudinalMeters: 4_500, longitudinalMeters: 4_500),
            journeyProvider: { _ in nil }, userProvider: userProvider, inlineScope: scope,
            loadInlinePage: loadPage, failedInlineMediaID: failedPage, importPicker: importPicker,
            removeOne: removeOne, undoRemoval: undoRemoval, removePlace: removePlace)
            .environment(\.allowsPublishedBubbleAccess, false)
            .environment(\.allowsPostManagementMenu, false)
            .environment(\.allowsPersonalPOIPinning, false)
            .environment(\.publishedPostReadGrant, nil)
            .environment(\.ownerMapPostBubbleRead, nil)
    }
}

struct PostBubbleReplayStatus: View {
    let loading: Bool
    let retry: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            if loading {
                ProgressView("Loading memories")
            } else {
                ContentUnavailableView("Memories unavailable", systemImage: "bubble.left")
                    .fixedSize(horizontal: false, vertical: true)
                if let retry { Button("Try again", action: retry) }
            }
            Button("Back to Post") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

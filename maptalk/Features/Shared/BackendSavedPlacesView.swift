import SwiftUI
import CoreLocation

/// Saved places are bookmarks, never check-ins or permission to publish there.
struct BackendSavedPlacesView: View {
    @ObservedObject var store: BackendStore
    @State private var isLoading = false
    @State private var issue: String?

    var body: some View {
        List {
            if let issue { Text(issue).foregroundStyle(.secondary) }
            if store.savedPlaces.isEmpty, !isLoading, issue == nil {
                ContentUnavailableView("No saved places", systemImage: "bookmark",
                    description: Text("Save a place from its card to find it here."))
            }
            ForEach(store.savedPlaces) { saved in
                NavigationLink {
                    SavedPlaceDestination(saved: saved, store: store)
                } label: {
                    Label(saved.place.name, systemImage: "mappin")
                }
                .contextMenu {
                    Button("Unsave", role: .destructive) {
                        Task {
                            do { try await store.setPlaceSaved(saved.id, saved: false) }
                            catch { issue = poiInteractionError(error) }
                        }
                    }
                }
            }
            if isLoading { ProgressView() }
            if store.hasMoreSavedPlaces {
                Button("Load more") { Task { await load(more: true) } }.disabled(isLoading)
            }
        }
        .navigationTitle("Saved places")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load(more: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do { try await store.loadSavedPlaces(more: more); issue = nil }
        catch is CancellationError { }
        catch { issue = poiInteractionError(error) }
    }
}

extension RatedPOI {
    /// A bookmark supplies the canonical landmark, not a visit or permission to see a visit.
    static func bookmarkedLandmark(_ poi: POI) -> RatedPOI {
        .init(poi: poi, highlight: nil, secondary: nil, media: [], checkIns: [], comments: [],
              endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0), tags: [],
              isFavoritedByCurrentUser: true, favoritesCount: 0)
    }
}

/// Both the map sheet and the legacy Saved list open the same standalone
/// place history. No personal browsing user: this is not a check-in slice.
struct SavedPlaceHistoryCard: View {
    let place: RatedPOI
    let isExpanded: Bool
    var onCollapsedTap: (() -> Void)? = nil
    let userProvider: (UUID) -> User?

    var body: some View {
        PublicPOIPlaceHistoryHost(place: place, isExpanded: isExpanded) { loaded in
            ExperienceDetailView(mode: .poi(loaded), isExpanded: isExpanded,
                usesUpdatedPOIStyle: true, onCollapsedTap: onCollapsedTap, userProvider: userProvider)
        }
        .environment(\.demoSavedHistoryPlaceID, place.id)
        .environment(\.allowsPersonalPOIPinning, true)
        .id(place.id)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("saved-place.history-card")
    }
}

/// The personal map uses the same place overview, but its supplied visits are
/// the whole scope. Do not load the public place history or its discussion.
struct OwnerPlaceHistoryCard: View {
    let place: RatedPOI
    let isExpanded: Bool
    var onCollapsedTap: (() -> Void)? = nil
    let userProvider: (UUID) -> User?
    @Environment(\.appEnv) private var environment

    var body: some View {
        let owner = environment.currentUser.id
        if !place.checkIns.isEmpty, place.checkIns.allSatisfy({ $0.userId == owner }) {
            ExperienceDetailView(mode: .poi(place), isExpanded: isExpanded,
                usesUpdatedPOIStyle: true, onCollapsedTap: onCollapsedTap, userProvider: userProvider)
                .environment(\.isOwnerPlaceHistory, true)
                .environment(\.privateCheckInViewerID, owner)
                .environment(\.allowsPersonalPOIPinning, true)
                // The existing contributor viewer prepares only the supplied
                // visit IDs on a tap. Don't fetch every historic video on open.
                .environment(\.experienceLiveMediaHydrationEnabled, false)
                .id(place.id)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("owner-place.history-card")
        }
    }
}

private struct SavedPlaceDestination: View {
    let saved: BackendSavedPlace
    let store: BackendStore

    private var place: RatedPOI {
        .bookmarkedLandmark(.init(id: saved.place.id, name: saved.place.name,
            coordinate: .init(latitude: saved.place.coordinate.latitude, longitude: saved.place.coordinate.longitude),
            category: POICategory(rawValue: saved.place.category) ?? .other))
    }

    var body: some View {
        SavedPlaceHistoryCard(place: place, isExpanded: true, userProvider: store.user(for:))
        .navigationTitle(saved.place.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

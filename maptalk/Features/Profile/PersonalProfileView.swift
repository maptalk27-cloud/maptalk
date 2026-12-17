import SwiftUI
import MapKit

/// The signed-in person's profile and map share one archive. Friend preview
/// only receives the already shared projection, never the private archive.
struct PersonalProfileView: View {
    @Environment(\.dismiss) private var dismiss
    private var environment: AppEnvironment { source.profile.environment }
    private var guest: Bool { source.visiting || previewing }
    @State private var previewing = false
    @StateObject private var source: ProfileArchiveSource
    @State private var section: ProfileKind = .post
    @State private var filters: [ProfileKind: ProfileFilterState] = [:]
    @State private var isMap = false
    @State private var postLayout = ProfilePostLayout()
    @State private var loadedLayoutFile: URL?
    @State private var layoutError = false
    @State private var ownerViewport: MapCameraPosition?
    @State private var fromRow = false
    private enum MapFocus { case none, overOverview, hidingTabs }
    @State private var mapFocus = MapFocus.none
    @State private var request: ProfileFocusRequest?
    @State private var returningPostID: String?
    @State private var mapFilters = ProfileFilterState()
    @State private var layers = Set(ProfileKind.allCases)

    init(viewModel: @autoclosure @escaping () -> UserMapViewModel, presented: Bool = false) {
        _source = StateObject(wrappedValue: ProfileArchiveSource(profile: viewModel(), visiting: presented))
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        _previewing = State(initialValue: args.contains("--profile-b-friend") || args.contains("--compare-friend"))
        _isMap = State(initialValue: !presented && args.contains("--compare-map"))
        if ProcessInfo.processInfo.arguments.contains("--profile-map-camera-fixture") {
            // Start with two real demo POIs on screen, as if this overview had
            // previously been panned here. Tapping and moving use native MapKit.
            _ownerViewport = State(initialValue: .region(.init(
                center: .init(latitude: 47.1, longitude: -119.0),
                latitudinalMeters: 340_000, longitudinalMeters: 340_000)))
        }
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack {
                profile
                    .opacity(isMap ? 0 : 1)
                    .allowsHitTesting(!isMap).accessibilityHidden(isMap)
                if isMap { map.zIndex(1) }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(guest || (isMap && (fromRow || mapFocus == .hidingTabs)) ? .hidden : .automatic, for: .tabBar)
        }
        .onChange(of: layoutFile, initial: true) { _, file in
            loadedLayoutFile = nil
            postLayout = ProfilePostLayout()
            guard let file else { return }
            do {
                postLayout = try ProfilePostLayout.load(from: file)
                loadedLayoutFile = file
            } catch { layoutError = true }
        }
        .alert("Map layout unavailable", isPresented: $layoutError) {
            Button("OK", role: .cancel) {}
        } message: { Text("Changes to the layout couldn't be saved on this device.") }
        .task(id: bookmarkDemand) {
            guard bookmarkDemand else { return }
            await source.prepareBookmarks(all: true)
        }
    }

    private var layoutFile: URL? {
        guard !source.visiting else { return nil }
        var namespace = environment.backend?.privateMapEditorNamespace ?? "demo-\(environment.currentUser.id)"
        #if DEBUG && targetEnvironment(simulator)
        if MyMapLayoutComparisonPreview.isRequested { namespace = "comparison-" + namespace }
        #endif
        return URL.applicationSupportDirectory.appending(path: "ProfilePostLayouts/\(namespace).json")
    }

    private func saveLayout(_ snapshot: MapEditablePostMapSnapshot, replacing previous: MapEditablePostMapSnapshot) {
        guard let file = loadedLayoutFile, file == layoutFile else { layoutError = true; return }
        postLayout.accept(snapshot, replacing: previous)
        do { try postLayout.save(to: file) } catch { layoutError = true }
    }

    private var bookmarkDemand: Bool {
        !guest && (isMap ? !fromRow && layers.contains(.saved) : section == .saved)
    }

    private func toggleAudience() {
        if source.visiting { dismiss() } else { previewing.toggle() }
    }

    private func openOverview() {
        request = nil
        mapFocus = .none
        fromRow = false
        isMap = true
    }

    private var profile: some View {
        let visible = guest ? source.guestEntries : source.entries
        let counts: [ProfileKind: Int] = [
            .visit: Set(visible.lazy.filter { $0.kind == .visit }.compactMap(\.placeID)).count,
            .post: visible.lazy.filter { $0.kind == .post }.count
        ]
        let key = guest ? .post : section
        let archiveFilter: Binding<ProfileFilterState> = guest ? .constant(.init())
            : Binding(get: { filters[key] ?? .init() }, set: { filters[key] = $0 })
        return UserProfileView(viewModel: source.profile,
            personalArchive: .init(isGuest: guest, section: $section, counts: counts,
                toggleAudience: toggleAudience,
                openMap: openOverview,
                filterBar: guest ? nil : ProfileFilterBar(
                    state: archiveFilter, entries: key == .post ? source.ownerPostGrid : source.entries,
                    section: key),
                archive: { scroll in
                    PersonalProfileArchive(source: source, isGuest: guest,
                                           section: $section, filter: archiveFilter, scroll: scroll,
                                           returningPostID: $returningPostID) { entry, queue in
                        returningPostID = nil
                        request = .init(entry: entry, queue: queue)
                        let opensMap = entry.kind == .post
                        fromRow = !opensMap
                        mapFocus = opensMap ? .overOverview : .hidingTabs
                        isMap = true
                    }
                }))
        .id(guest)
    }

    private var map: some View {
        let allowed = guest ? source.guestEntries : source.entries
        let scope = (guest || fromRow) ? allowed : allowed.filter { layers.contains($0.kind) }
        let profileMap = !fromRow
        let editable = profileMap && !guest
        var filtered = (guest || fromRow) ? allowed : mapFilters.filtered(entries: scope, section: nil)
        // A row can be outside the map's filters. Keep the grid reachable during
        // browsing without rewriting the owner's layer or filter selections.
        if editable, let request, request.entry.kind == .post, filtered.count < allowed.count {
            let missing = Set(request.queue.map(\.id)).subtracting(filtered.map(\.id))
            filtered += allowed.filter { $0.kind == .post && missing.contains($0.id) }
        }
        let visible = editable ? postLayout.applying(to: filtered) : filtered
        let tools: ((Binding<Bool>, Binding<Bool>) -> ProfileOwnerMapTools)? = editable ? { editing, showingFilters in
            ProfileOwnerMapTools(filters: $mapFilters, layers: $layers, editing: editing,
                                 entries: allowed, showingFilters: showingFilters)
        } : nil
        return ProfileMapView(entries: visible, environment: environment, isGuestPreview: guest,
            postOwnerID: profileMap ? source.user.id : nil,
            ownerTools: tools, acceptLayout: saveLayout,
            folderNames: editable ? postLayout.names : [:], request: $request,
            initialViewport: guest || fromRow ? nil : ownerViewport,
            onLeaveOverview: { ownerViewport = $0 },
            onBackToList: { lastPost in
                returningPostID = lastPost
                isMap = false; fromRow = false; mapFocus = .none; request = nil
            },
            onFocusChange: { focused, preservesViewport in
                // The compact sheet covers the bottom tabs. Hiding them too
                // would resize the map underneath a pin the user just tapped.
                // If tabs were already hidden, leave the viewport alone as well.
                if !focused { mapFocus = .none }
                else if preservesViewport && !fromRow && mapFocus != .hidingTabs { mapFocus = .overOverview }
                else { mapFocus = .hidingTabs }
            })
        .overlay(alignment: .top) {
            if guest {
                ProfileMapIdentityBadge(user: source.user).frame(minHeight: 44).allowsHitTesting(false)
            }
        }
    }
}

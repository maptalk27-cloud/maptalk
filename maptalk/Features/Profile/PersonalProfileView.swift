import SwiftUI
import MapKit

/// The signed-in person's profile and map share one archive. Friend preview
/// only receives the already shared projection, never the private archive.
struct PersonalProfileView: View {
    enum Presentation {
        case archive
        case simpleOwner(onPreviewFriend: (() -> Void)? = nil)
        case friendPreview(onBack: () -> Void)
    }

    let environment: AppEnvironment
    private let presentation: Presentation
    @StateObject private var source: ProfileATrialSource
    @State private var guest = false
    @State private var section: ProfileATrialKind = .visit
    @State private var filters: [ProfileATrialKind: ProfileATrialFilterState] = [:]
    @State private var isMap = false
    @State private var postLayout = ProfilePostLayout()
    @State private var loadedLayoutFile: URL?
    @State private var layoutError = false
    @State private var ownerViewport: MapCameraPosition?
    @State private var fromRow = false
    private enum MapFocus { case none, overOverview, hidingTabs }
    @State private var mapFocus = MapFocus.none
    private var hasCard: Bool { mapFocus != .none }
    @State private var request: ProfileATrialFocusRequest?
    @State private var returningPostID: String?
    @State private var mapFilters = ProfileATrialFilterState()
    @State private var layers = Set(ProfileATrialKind.allCases)

    init(environment: AppEnvironment, presentation: Presentation = .archive) {
        self.environment = environment
        self.presentation = presentation
        _source = StateObject(wrappedValue: ProfileATrialSource(environment: environment))
        if case .simpleOwner = presentation { _section = State(initialValue: .post) }
        if case .friendPreview = presentation { _guest = State(initialValue: true) }
        #if DEBUG && targetEnvironment(simulator)
        if case .simpleOwner = presentation, MyMapLayoutComparisonPreview.isRequested,
           ProcessInfo.processInfo.arguments.contains("--compare-map") {
            _isMap = State(initialValue: true)
        }
        if case .archive = presentation, ProcessInfo.processInfo.arguments.contains("--profile-b-friend") {
            _guest = State(initialValue: true)
        }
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
            .overlay(alignment: .bottom) {
                if !usesSimpleProfile && !isMap {
                    ArchiveMapListToggle(isMap: false, action: openOverview)
                        .accessibilityIdentifier("profile-b.open-map")
                        .padding(.bottom, 18)
                }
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
            guard bookmarkDemand != .none else { return }
            await source.prepareBookmarks(all: bookmarkDemand == .all)
        }
    }

    private var layoutFile: URL? {
        guard case .simpleOwner = presentation else { return nil }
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

    private enum BookmarkDemand: Equatable { case none, first, all }
    private var usesSimpleProfile: Bool {
        if case .archive = presentation { return guest }
        return true
    }

    private func toggleAudience() {
        switch presentation {
        case let .friendPreview(onBack): onBack()
        case let .simpleOwner(onPreviewFriend?): onPreviewFriend()
        default: guest.toggle()
        }
    }

    private var bookmarkDemand: BookmarkDemand {
        guard !guest else { return .none }
        if isMap { return !fromRow && layers.contains(.saved) ? .all : .none }
        guard section == .saved else { return .none }
        return usesSimpleProfile ? .all : .first
    }

    private func openOverview() {
        request = nil
        mapFocus = .none
        fromRow = false
        isMap = true
    }

    private var profile: some View {
        // The original tab counts published posts. The simple profile counts
        // only the records available to the current viewer.
        var counts: [ProfileATrialKind: Int] = [.post: source.publishedPostCount]
        if usesSimpleProfile {
            // The POI stat is a place count, not a total of check-in rows.
            let visible = guest ? source.guestEntries : source.entries
            counts[.visit] = Set(visible.lazy.filter { $0.kind == .visit }.compactMap(\.placeID)).count
            counts[.post] = visible.lazy.filter { $0.kind == .post }.count
        } else {
            counts[.visit] = 0
            counts[.saved] = 0
            for entry in source.entries where entry.kind != .post { counts[entry.kind, default: 0] += 1 }
            if !source.hasExactSavedCount { counts[.saved] = nil }
        }
        let key = guest ? .post : section
        let archiveFilter: Binding<ProfileATrialFilterState> = guest ? .constant(.init())
            : Binding(get: { filters[key] ?? .init() }, set: { filters[key] = $0 })
        return UserProfileView(viewModel: .init(environment: environment, context: .me),
            personalArchive: .init(isGuest: guest, usesSimpleProfile: usesSimpleProfile, section: $section, counts: counts,
                toggleAudience: toggleAudience,
                openMap: openOverview,
                filterBar: guest ? nil : ProfileATrialFilterBar(
                    state: archiveFilter, entries: key == .post ? source.ownerPostGrid : source.entries,
                    section: key, horizontalInset: 0, filterOnly: usesSimpleProfile),
                archive: { scroll in
                    PersonalProfileArchive(source: source, isGuest: guest, usesSimpleProfile: usesSimpleProfile,
                                           section: $section, filter: archiveFilter, scroll: scroll,
                                           returningPostID: $returningPostID) { entry, queue in
                        returningPostID = nil
                        request = .init(entry: entry, queue: queue)
                        let opensMap = usesSimpleProfile && entry.kind == .post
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
        let profileMap = usesSimpleProfile && !fromRow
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
            ProfileOwnerMapTools(filters: $mapFilters.facets, layers: $layers, editing: editing,
                                 entries: allowed, showingFilters: showingFilters)
        } : nil
        return ProfileATrialUnifiedMap(entries: visible, environment: environment, isGuestPreview: guest,
            usesTopBackButton: usesSimpleProfile, postOwnerID: profileMap ? source.user.id : nil,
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
            if !usesSimpleProfile || guest {
                ProfileATrialMapTools(user: source.user, canFilter: !guest && !fromRow && !hasCard,
                    filters: $mapFilters, layers: $layers, entries: scope) {
                    if case .archive = presentation, !guest {
                        ArchiveMapOrganizerButton(environment: environment)
                    }
                }
                .padding(.horizontal,14).padding(.top,4)
            }
        }
    }
}

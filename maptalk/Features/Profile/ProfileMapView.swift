import Combine
import MapKit
import SwiftUI

extension CLLocationCoordinate2D {
    var mapPinOverlapKey: SIMD2<Int> {
        .init(Int((latitude * 1_000_000).rounded()), Int((longitude * 1_000_000).rounded()))
    }
}

/// A list chooses the starting entry and swipe sequence, never the map's pins.
struct ProfileFocusRequest: Identifiable {
    let id = UUID()
    let entry: ProfileEntry
    let queue: [ProfileEntry]
}

/// A friend preview is not another signed-in account. Native card controls
/// must not read/write the owner's saved flags, visit counts or caption editor.
@MainActor
private final class GuestPreviewServices: LocationService, NotificationService, POIRepository, ActivePOIRepository, RealRepository {
    let authorization = CurrentValueSubject<CLAuthorizationStatus,Never>(.denied)
    let location = CurrentValueSubject<CLLocation?,Never>(nil)
    func requestWhenInUse() {}
    func postLocal(_ title:String, body:String) {}
    func near(_ coordinate:CLLocationCoordinate2D)->AnyPublisher<[RatedPOI],Never> { Just([]).eraseToAnyPublisher() }
    func active(in region:MKMapRect?)->AnyPublisher<[RatedPOI],Never> { Just([]).eraseToAnyPublisher() }
    func active(in region:MKMapRect?)->AnyPublisher<[RealPost],Never> { Just([]).eraseToAnyPublisher() }

    static let environment: AppEnvironment = {
        let none = GuestPreviewServices()
        return AppEnvironment(build: .init(configuration:.debug, featureFlags:[]), location:none,
            notifications:none, activePOIRepo:none, poiRepo:none, realRepo:none,
            myMapArchive:MyMapArchiveStore(currentUserID:UUID(), startsEmpty:true))
    }()
}

extension AppEnvironment {
    /// Render an existing card without giving its profile, comments or media
    /// controls a route to the signed-in account, location or backend.
    static var detachedReaderPreview: AppEnvironment { GuestPreviewServices.environment }
}

@MainActor
private struct ProfileVisitSequence {
    struct Stop { let entry: ProfileEntry; let pinID: String }
    let pager: ExperienceDetailView.SequencePager
    let stops: [UUID:Stop]
    let first: UUID
    let userProvider: (UUID) -> User?

    init?(starting entry: ProfileEntry, queue: [ProfileEntry],
          index: ProfileMapIndex, environment: AppEnvironment, isGuestPreview:Bool) {
        var items: [ExperienceDetailView.SequencePager.Item] = []
        var stops: [UUID:Stop] = [:]
        var authors = Set<UUID>()
        var first: UUID?
        for row in queue where row.kind == .visit {
            guard let pin = index.pin(for: row.id), let visit = row.checkIn, var poi = row.poi,
                  stops[visit.id] == nil else { continue }
            poi.checkIns = [visit]; poi.media = visit.media; poi.comments = []
            if isGuestPreview { authors.insert(visit.userId) }
            if row.id == entry.id { first = visit.id }
            stops[visit.id] = Stop(entry: row, pinID: pin.id)
            items.append(.init(id: visit.id, mode: .poi(poi)))
        }
        guard let first else { return nil }
        self.first=first; self.stops=stops
        var pager = ExperienceDetailView.SequencePager(items: items)
        if !isGuestPreview {
            let owner = environment.currentUser.id
            let rows = environment.backend?.cachedRecords(for: items.map(\.id))
            // Missing metadata can gain photo slots later; keep the live
            // path for that case rather than freezing an incomplete review.
            if rows == nil || rows?.count == items.count {
                let metadata = Dictionary(uniqueKeysWithValues: (rows ?? []).filter { $0.ownerId == owner }
                    .map { ($0.id, $0.media.map(\.id)) })
                pager.ownerReview = PersonalPOISliceSequence.pages(in: items, ownerID: owner,
                    metadataMediaIDs: metadata, chronologicalPOIHistory: true)
            }
        }
        self.pager = pager
        if isGuestPreview {
            let people = authors.reduce(into:[UUID:User]()) { $0[$1] = environment.user(for:$1) }
            userProvider = { people[$0] }
        } else {
            userProvider = environment.user(for:)
        }
    }
}

@MainActor
struct ProfileMapView: View {
    private typealias Pin = ProfileMapIndex.Pin
    private struct AnnotationPoint: Identifiable {
        let pins: [Pin]
        let anchor: UnitPoint
        var pin: Pin { pins[0] }
        var id: String { pin.id }
    }
    private enum Card {
        case visits(ProfileVisitSequence)
        case ownerPlaceHistory(pinID: String, ownerID: UUID)
        case notebook(ProfileEntry, MapPostStore)
        case bookmark(ProfileEntry, RatedPOI)
        case road(UUID)

        var notebookStore: MapPostStore? {
            if case .notebook(_, let store) = self { return store }
            return nil
        }
    }
    private let index: ProfileMapIndex
    private let mapPoints: [AnnotationPoint]
    private let ownerSnapshot: MapEditablePostMapSnapshot
    @State private var ownerPinDrag = MapEditablePostPinDrag()
    @StateObject private var placementArea = MapPostPinCoverageCache()
    @Environment(\.colorScheme) private var colorScheme
    @State private var postClusters = PostMapClusters()
    @State private var postFlight = PostMapClusters.FlightSampler()
    @Environment(\.accessibilityReduceMotion) private var reducePostMotion
    /// Overview order includes all memories. Only visits enter the POI pager.
    private let mapMemories: [ProfileEntry]
    private let inventory: String
    let environment: AppEnvironment
    let isGuestPreview: Bool
    let postOwnerID: UUID
    let ownerTools: ((Binding<Bool>, Binding<Bool>) -> ProfileOwnerMapTools)?
    @State private var filterRequested = false
    // A Post inspected on the map is a selection, not a navigation destination.
    private var onPostMap: Bool { card == nil || card?.notebookStore != nil }
    // Only a preview of my own profile needs to detach my signed-in controls.
    private var previewingSelf: Bool { isGuestPreview && postOwnerID == environment.currentUser.id }
    private var editingPosts: Bool { ownerTools != nil && ownerPinDrag.isEditingMap }
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Binding var request: ProfileFocusRequest?
    let onLeaveOverview: (MapCameraPosition) -> Void
    let onBackToList: (String?) -> Void
    let onFocusChange: (_ hasCard: Bool, _ preservesViewport: Bool) -> Void
    @State private var card: Card?
    @State private var openedBubble: JourneyPost?
    @State private var selected: UUID?
    @State private var listPostIDs: Set<UUID>?
    @State private var returnToList = false
    @State private var position: MapCameraPosition = .automatic
    @State private var didChooseInitialViewport = false
    @State private var overviewPosition: MapCameraPosition?
    @State private var currentRegion: MKCoordinateRegion?
    @State private var actualCamera: MapCamera?
    @StateObject private var flight = MyMapFlightController()
    @StateObject private var presentation = MapExperiencePresentation(compactDetent:.fraction(ProfileCardPagingLayout.poiFraction),
                                                                       keepsSheetMountedOnSelection:true)

    init(entries:[ProfileEntry], environment:AppEnvironment, isGuestPreview:Bool, postOrder: [ProfileEntry], postOwnerID: UUID,
         ownerTools: ((Binding<Bool>, Binding<Bool>) -> ProfileOwnerMapTools)?,
         request:Binding<ProfileFocusRequest?>, initialViewport: MapCameraPosition?,
         onLeaveOverview: @escaping (MapCameraPosition) -> Void, onBackToList: @escaping (String?) -> Void,
         onFocusChange:@escaping (Bool, Bool)->Void = { _, _ in }) {
        self.environment=environment; self.isGuestPreview=isGuestPreview; self._request=request
        self.postOwnerID = postOwnerID
        self.ownerTools = isGuestPreview ? nil : ownerTools
        self.onLeaveOverview=onLeaveOverview
        _position = State(initialValue: initialViewport ?? .automatic)
        _didChooseInitialViewport = State(initialValue: initialViewport != nil)
        self.onBackToList=onBackToList; self.onFocusChange=onFocusChange
        let privatePlaces: Set<UUID> = !isGuestPreview && environment.myMapArchive.currentUserID == environment.currentUser.id
            ? environment.myMapArchive.knownPrivateOnlyPOIIDs { environment.backend?.canonicalPlaceID(for: $0) ?? $0 } : []
        let index=ProfileMapIndex(entries:entries, privateOnlyOwnerPlaceIDs: privatePlaces,
                                        roadOwnerID: isGuestPreview ? nil : environment.currentUser.id)
        self.index=index
        mapMemories=index.pins.flatMap(\.memories).sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
        // All Posts use the shared map layer. At an exact overlap the POI
        // stays tappable below the Post's tip, without moving either coordinate.
        let timeline = index.ownerPostTimeline(postOrder, owner: postOwnerID)
        let records = timeline.compactMap { row -> MapEditablePostRecord? in
            guard let post = row.post,
                  !isGuestPreview || (!row.isPrivate && post.visibility != .privateOnly) else { return nil }
            return MapPostStore.layoutRecord(post, at: post.locationID ?? post.id, owner: postOwnerID)
        }
        ownerSnapshot = .init(records: records, selectedID: nil)
        let postPoints = Set(records.map { $0.coordinate.mapPinOverlapKey })
        let places = index.pins.filter { $0.kind != .post }
        let groups = Dictionary(grouping: places) { $0.coordinate.mapPinOverlapKey }
        mapPoints = places.compactMap { pin in
            let key = pin.coordinate.mapPinOverlapKey
            guard let pins = groups[key], pins.first?.id == pin.id else { return nil }
            return AnnotationPoint(pins: pins, anchor: postPoints.contains(key) ? .top : .center)
        }
        var p=0,v=index.roads.count,s=0
        for pin in index.pins { for entry in pin.members {
            switch entry.kind { case .post:p+=1; case .visit:v+=1; case .saved:s+=1 }
        }}
        inventory="posts=\(p);visits=\(v);saved=\(s)"
    }

    private var listPostID: String? {
        guard listPostIDs != nil, let selected else { return nil }
        return postEntry(selected)?.id
    }

    private func leaveOverview() {
        if !isGuestPreview, let actualCamera { onLeaveOverview(.camera(actualCamera)) }
        flight.cancelActiveTransition()
        if card != nil { presentation.dismiss(preservingDetent: true) }
        onBackToList(listPostID)
    }

    private var mapFilters: Binding<Bool> {
        // The filter sheet and the Post cannot present over each other.
        Binding(get: { filterRequested && card == nil }, set: { requested in
            filterRequested = requested
            if requested && card != nil { closeFocusedCard() }
        })
    }

    private var cardPresented: Binding<Bool> {
        Binding(get: { presentation.isPresented }, set: { presented in
            // Only the sheet's own dismissal returns a list swipe to the grid.
            // Map actions dismiss through presentation.dismiss() and stay in place.
            if !presented, presentation.isPresented, listPostIDs != nil, !editingPosts {
                returnToList = true
            }
            presentation.isPresented = presented
        })
    }

    var body: some View {
        GeometryReader { geo in
            let vp=MapCameraViewport(size:geo.size,topInset:54,bottomInset:geo.safeAreaInsets.bottom)
            ZStack {
                archiveMap(vp, frame: geo.frame(in: .global))
                    .ignoresSafeArea(.container,edges:.top)
                if index.pins.isEmpty && index.roads.isEmpty {
                    Text("No places to show").font(.subheadline.weight(.semibold))
                        .padding(.horizontal,14).padding(.vertical,8).background(.regularMaterial,in:Capsule())
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment:.topLeading) {
                if onPostMap {
                    Button(action: leaveOverview) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        .frame(minWidth: 44, minHeight: 44).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).modifier(ProfileMapGlass())
                    .padding(.leading, 15).padding(.top, 8)
                    .accessibilityLabel("Back to list")
                    .accessibilityIdentifier("profile-a.return-list")
                    .accessibilityValue(editingPosts ? "" : inventory)
                } else {
                    Button {
                        if card != nil { closeFocusedCard() } else { leaveOverview() }
                    } label: {
                        Image(systemName:"chevron.left").font(.body.weight(.semibold))
                            .frame(width:38,height:38).background(.regularMaterial,in:Circle())
                            .frame(width:44,height:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.leading,12).padding(.top,4)
                    .accessibilityLabel(card == nil ? "Back to list" : "Back")
                    .accessibilityIdentifier(card == nil ? "profile-a.return-list" : "profile-a.focused-map.back")
                    .accessibilityValue(card == nil ? inventory : (currentEntry.map { entry in
                        entry.title + (entry.date == .distantPast ? "" : " · " + entry.date.formatted(date:.abbreviated,time:.shortened))
                    } ?? ""))
                }
            }
            .overlay(alignment: .topTrailing) {
                if onPostMap, let ownerTools {
                    ownerTools(postEditor.editing, mapFilters)
                        .disabled(ownerPinDrag.isActive)
                        .padding(.trailing, 15).padding(.top, 8)
                }
            }
            .overlay(alignment: .bottom) {
                if editingPosts && card == nil {
                    Text(index.pins.contains { $0.kind == .post } ? "Drag a Post to move it" : "No Posts to move")
                        .font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule()).padding(.bottom, 18)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of:request?.id,initial:true) { _, _ in
                guard let r=request else { return }
                didChooseInitialViewport=true
                if r.entry.kind == .post {
                    guard let start = r.entry.post.flatMap({ postEntry($0.id) }), let post = start.post,
                          let center = start.coordinate else { onBackToList(nil); return }
                    let ids = Set(r.queue.compactMap { $0.post?.id })
                    guard ids.contains(post.id), ownerSnapshot.recordIDs.contains(post.id) else { onBackToList(nil); return }
                    previewPost(post.id, listIDs: ids)
                    frameEntry(start, center: center, viewport: vp)
                } else {
                    show(r.entry,queue:r.queue,list:true,viewport:vp)
                }
            }
            .onChange(of:index.pins.isEmpty && index.roads.isEmpty,initial:true) { _, empty in
                // A worldwide archive should not start with a stack of pins at
                // continent scale. Seed once; never recenter while browsing.
                guard !empty, !didChooseInitialViewport, request == nil,
                      !position.positionedByUser,
                      let center=mapMemories.first?.coordinate ?? index.pins.first?.coordinate
                        ?? index.roads.first.flatMap({ index.roadEntries[$0.id]?.coordinate }) else { return }
                didChooseInitialViewport=true
                position = .region(.init(center:center,latitudinalMeters:18_000,longitudinalMeters:18_000))
            }
            .onChange(of: ownerSnapshot.records.map(\.id)) { _, ids in
                guard !editingPosts, let store = card?.notebookStore, let id = store.selectedID else { return }
                guard ids.contains(id) else { closeFocusedCard(); return }
                store.refreshLayout(ownerSnapshot.records)
            }
            .onChange(of: focusedRoadIsMissing) { _, missing in
                if missing { closeFocusedCard() }
            }
            .onChange(of: focusedOwnerHistoryIsMissing) { _, missing in
                if missing { closeFocusedCard() }
            }
            .sheet(isPresented:cardPresented,onDismiss: {
                guard card != nil, !presentation.didDismiss() else { return }
                finishSelection()
            }) {
                cardContents(vp)
                    .fullScreenCover(item: $openedBubble) { journey in
                        if !isGuestPreview {
                            let record = UserMapRecord(id: journey.id, timestamp: journey.createdAt, kind: .journey(journey))
                            MyMapMapDestination(records: [record], selectedRecord: record,
                                entryRegion: MKCoordinateRegion(center: journey.coordinate, latitudinalMeters: 4_500,
                                                                 longitudinalMeters: 4_500),
                                journeyProvider: ownerBubble(for:), userProvider: environment.user(for:))
                                .environment(\.allowsPersonalPOIPinning, false)
                        }
                    }
            }
        }
    }

    private var focusedRoadID: UUID? {
        if case let .road(id)? = card { return id }
        return nil
    }
    private var focusedRoadIsMissing: Bool {
        focusedRoadID.map { index.roadEntries[$0] == nil } ?? false
    }
    private var focusedOwnerHistoryPin: Pin? {
        guard case let .ownerPlaceHistory(pinID, ownerID)? = card,
              !isGuestPreview, ownerID == environment.currentUser.id,
              ownerID == environment.myMapArchive.currentUserID else { return nil }
        return index.pin(id: pinID)
    }
    private var focusedOwnerHistoryIsMissing: Bool {
        guard case let .ownerPlaceHistory(_, ownerID)? = card else { return false }
        return focusedOwnerHistoryPin?.memories.contains {
            !$0.isGuestProjection && $0.kind == .visit && $0.checkIn?.userId == ownerID
        } != true
    }
    private var postEditor: MapPostEditor {
        let owner = postOwnerID
        return MapPostEditor(drag: ownerPinDrag, ownerID: owner, editingEnvironment: ownerTools == nil ? nil : environment,
            snapshot: { ownerSnapshot },
            enabled: { onPostMap && (isGuestPreview || environment.currentUser.id == owner) },
            sheetVisible: { card != nil }, expanded: { card != nil && presentation.isExpanded },
            previewID: { selected },
            preview: { id in previewPost(id) },
            dismissPreview: closeFocusedCard,
            beforeLift: { listPostIDs = nil; flight.cancelActiveTransition() })
    }

    private func archiveMap(_ vp: MapCameraViewport, frame: CGRect) -> some View {
        let editor = postEditor
        let posts = PostMapLayer(editor: editor, layout: postClusters)
        let trace = MapPostPlacementArea(polygons: ownerTools != nil ? placementArea.polygons : [],
                                         scheme: colorScheme, editing: editingPosts || ownerPinDrag.isActive)
        return MapReader { proxy in
            Map(position:$position, interactionModes: ownerPinDrag.isActive ? [] : .all) {
                trace
                if !index.roads.isEmpty {
                    RecordedRoadLayer(roads: index.roads, selectedID: focusedRoadID,
                                      offersAccessiblePlayback: voiceOverEnabled) { id in
                        openRoadLine(id, viewport: vp)
                    }
                }
                posts.annotations(proxy: proxy, camera: actualCamera,
                    viewport: card == nil ? vp : cardViewport(vp, for: currentEntry?.kind ?? .post),
                    clusters: $postClusters, reduceMotion: reducePostMotion) { target in
                    flight.cancelActiveTransition()
                    position = target
                }
                editor.annotations(in: posts)
                ForEach(mapPoints) { point in
                    Annotation("", coordinate: point.pin.coordinate, anchor: point.anchor) {
                        annotation(point, vp).opacity(editingPosts ? 0.4 : 1).allowsHitTesting(!editingPosts)
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(.standard(elevation:.flat))
            .mapControls {}
            .gesture(editor.hold(proxy: proxy, frame: frame, clusters: posts.layout))
            .overlay {
                trace.highlight(ownerPinDrag, using: proxy, frame: frame)
                editor.overlay(proxy: proxy, frame: frame)
            }
            .background { editor.outsideTap }
            .accessibilityIdentifier("profile-a.unified-map")
            .modifier(MapPostTraceUpdates(cache: placementArea, environment: environment,
                                          editing: trace.editing, enabled: ownerTools != nil))
            .onChange(of: editingPosts) { _, editing in
                guard editing else { return }
                if MapStartupLocation.usable(environment.location.location.value) == nil {
                    environment.location.requestWhenInUse()
                }
            }
            .onChange(of: posts.pins, initial: true) { _, _ in
                postClusters = posts.resolve(using: proxy, size: vp.size)
            }
            .onMapCameraChange(frequency: .continuous) { context in
                guard flight.pendingLandingRegion != nil || position.region != nil else { return }
                posts.update(using: proxy, size: vp.size, from: actualCamera, to: context.camera,
                             sampler: postFlight, flying: true, reduceMotion: reducePostMotion, clusters: $postClusters)
            }
            .onMapCameraChange(frequency:.onEnd) { context in
                posts.update(using: proxy, size: vp.size, from: actualCamera, to: context.camera, sampler: postFlight,
                             reduceMotion: reducePostMotion, clusters: $postClusters)
                actualCamera=context.camera
                currentRegion=context.region
            }
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
                if let id = RecordedRoadGeometry.tapped(tap.location, in: index.roads, project: {
                    proxy.convert($0, to: .global)
                }) { openRoadLine(id, viewport: vp) }
            }, isEnabled: !editingPosts && card == nil && !index.roads.isEmpty)
        }
    }
    private func openRoadLine(_ id: UUID, viewport: MapCameraViewport) {
        guard !editingPosts, let row = index.roadEntries[id], focusedRoadID != id else { return }
        show(row, queue: [], list:false, viewport: viewport)
    }
    private func postEntry(_ id: UUID) -> ProfileEntry? {
        let key = "post:" + id.uuidString
        return index.pin(for: key)?.representative
    }
    private func profileOriginal(_ id: UUID) -> MapEditablePostCard.Original? {
        guard ownerSnapshot.recordIDs.contains(id), let entry = postEntry(id), let post = entry.post else { return nil }
        return (post, entry.isPrivate)
    }
    private var currentEntry: ProfileEntry? {
        switch card {
        case .visits(let seq): return selected.flatMap{seq.stops[$0]?.entry}
        case .ownerPlaceHistory: return focusedOwnerHistoryPin?.representative
        case .notebook(let entry, _): return selected.flatMap(postEntry) ?? entry
        case .bookmark(let entry, _): return entry
        case .road(let id): return index.roadEntries[id]
        case nil: return nil
        }
    }
    private func label(_ pin:Pin)->String {
        let name = (pin.kind == .saved ? "Saved" : "POI") + " · " + pin.representative.title
        return pin.showsPrivateCheckInBadge ? name + ", private check-ins" : name
    }
    @ViewBuilder private func annotation(_ point:AnnotationPoint,_ vp:MapCameraViewport)->some View {
        if point.pins.count == 1 {
            Button { openPin(point.pin,vp) } label: { marker(point.pin) }
                .buttonStyle(.plain).accessibilityLabel(label(point.pin))
                .accessibilityIdentifier("profile-a.pin."+point.pin.id)
        } else {
            Menu {
                ForEach(point.pins) { pin in
                    Button { openPin(pin,vp) } label: {
                        Label(label(pin),systemImage:pin.kind == .saved ? "bookmark":"mappin")
                    }
                }
            } label: {
                marker(point.pin, showsPrivacy: false).overlay(alignment:.bottomLeading) {
                    Image(systemName:"square.stack.fill").font(.caption2).padding(3).background(.regularMaterial,in:Circle())
                }
            }.buttonStyle(.plain).accessibilityLabel("\(point.pins.count) map markers here")
                .accessibilityIdentifier("profile-a.stack."+point.id)
        }
    }
    @ViewBuilder private func marker(_ pin:Pin, showsPrivacy: Bool = true)->some View {
        let active = currentEntry.flatMap { index.pin(for:$0.id)?.id } == pin.id
        Group {
            if !isGuestPreview, !pin.representative.isGuestProjection,
                      let id = pin.representative.placeID.flatMap(UUID.init(uuidString:)),
                      let icon = environment.personalPOIPins.icon(for: id) {
                // Restyle only a POI already in this filtered owner map. Never
                // add a private pin to the visitor's map or convert a Post pin.
                PersonalPOIPinMarker(icon: icon, isSelected: active,
                    activity: pin.hasRecentOwnerSharedVisit() ? .recent(unseen: false, people: 1) : .quiet)
                    .overlay(alignment: .topTrailing) {
                        if pin.isSaved {
                            Image(systemName:"bookmark.fill").font(.system(size:9,weight:.bold))
                                .foregroundStyle(.black).padding(3).background(.white,in:Circle())
                        }
                    }
            } else if let poi=pin.representative.poi {
                UserMapMarker(category:poi.poi.category).scaleEffect(active ? 1.2 : 1)
                    .overlay(alignment:.topTrailing) {
                        if pin.isSaved {
                            Image(systemName:"bookmark.fill").font(.system(size:9,weight:.bold))
                                .foregroundStyle(.black).padding(3).background(.white,in:Circle())
                                .offset(x:5,y:-4)
                        }
                    }
            } else {
                Image(systemName:"bookmark.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(width:31,height:31).background(.black,in:Circle()).overlay { Circle().stroke(.white,lineWidth:2) }
            }
        }
        .overlay(alignment:.bottomLeading) {
            if showsPrivacy && pin.showsPrivateCheckInBadge { POIPrivateMapBadge() }
        }
        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
    }
    private func previewPost(_ id: UUID, listIDs: Set<UUID>? = nil) {
        guard let entry = postEntry(id), profileOriginal(id) != nil else { return }
        let store = card?.notebookStore ?? MapPostStore.layoutSession(owner: postOwnerID, records: ownerSnapshot.records)
        flight.cancelActiveTransition()
        listPostIDs = listIDs
        // A pin tap already has a viewport. Only a page swipe should fly.
        selected = id
        store.select(id)
        guard store.selectedID == id, card?.notebookStore !== store else { return }
        overviewPosition = nil
        didChooseInitialViewport = true
        card = .notebook(entry, store)
        onFocusChange(true, true)
        presentation.configureCompactDetent(.fraction(ProfileCardPagingLayout.postFraction))
        presentation.presentNewContent()
    }

    private func openPin(_ pin:Pin,_ vp:MapCameraViewport) {
        guard !editingPosts else { return }
        // Re-tapping the active pin must not rewind the visit under it.
        if focusedOwnerHistoryPin?.id == pin.id { return }
        let focusedMember=currentEntry.flatMap { entry in pin.memories.first { $0.id == entry.id } }
        guard let target=focusedMember ?? pin.memories.first ?? pin.members.first else { return }
        show(target,queue:mapMemories,list:false,viewport:vp)
    }
    private func show(_ e:ProfileEntry,queue:[ProfileEntry],list:Bool,viewport:MapCameraViewport) {
        guard let c=e.coordinate else { return }
        let next:Card
        if let road = e.recordedRoad {
            guard !isGuestPreview, index.roadEntries[road.id]?.id == e.id else {
                if list { onBackToList(nil) }
                return
            }
            next = .road(road.id)
        } else if index.pin(for:e.id) == nil { return }
        else if e.kind == .saved {
            guard !isGuestPreview, let place = e.savedPlaceForHistory(in: environment) else { return }
            next = .bookmark(e, place)
        } else if !list, !isGuestPreview, e.kind == .visit {
            // A list row selects one moment; a map pin selects the place.
            let owner = environment.currentUser.id
            guard owner == environment.myMapArchive.currentUserID, !e.isGuestProjection,
                  e.checkIn?.userId == owner, let pin = index.pin(for: e.id) else { return }
            next = .ownerPlaceHistory(pinID: pin.id, ownerID: owner)
        } else {
            guard let seq = ProfileVisitSequence(starting:e,queue:queue,index:index,environment:environment,
                                                isGuestPreview:isGuestPreview) else { return }
            next = .visits(seq)
        }
        // Tapping a landmark already on my map is inspection, not navigation.
        // Leave the camera binding alone, including when dismissing after a pan.
        let preservesViewport: Bool
        switch next {
        case .ownerPlaceHistory, .bookmark: preservesViewport = !list && !isGuestPreview
        default: preservesViewport = false
        }
        listPostIDs = nil
        if card == nil { returnToList = list }
        if preservesViewport {
            overviewPosition = nil
            didChooseInitialViewport = true
        } else if !returnToList, overviewPosition == nil {
            overviewPosition = actualCamera.map { .camera($0) } ?? position
        }
        onFocusChange(true, preservesViewport)
        card?.notebookStore?.close()
        flight.cancelActiveTransition()
        card=next
        switch next {
        case .visits(let seq): selected = seq.first
        default: selected = nil
        }
        if !preservesViewport { frameEntry(e, center: c, viewport: viewport) }
        presentation.configureCompactDetent(.fraction(compactFraction(for:e.kind)))
        presentation.presentNewContent()
    }
    private func frameEntry(_ entry: ProfileEntry, center: CLLocationCoordinate2D, viewport: MapCameraViewport) {
        let span = entry.post.map { min(max($0.radiusMeters * 8, 5500), 8000) } ?? 4500
        let target = cardViewport(viewport, for: entry.kind).framed(.init(center: center, latitudinalMeters: span, longitudinalMeters: span))
        currentRegion = target
        position = .region(target)
    }
    @ViewBuilder private func roadCard(_ id: UUID) -> some View {
        if let entry = index.roadEntries[id], let road = entry.recordedRoad,
           let label = FriendStoryFeed.roadStoryPlace(road) {
            let expand: (() -> Void)? = presentation.isExpanded ? nil : { presentation.expand() }
            FriendStoryRoadMediaFace(place: label, road: road, isActive: presentation.isPresented,
                                     onMediaTap: expand)
                .overlay(alignment: .bottomLeading) {
                    POIStoryPlaybackFooter(place: label, publishedAt: entry.date,
                        showsPrivateLock: entry.isPrivate, showsDirections: false)
                        .padding(.horizontal, 20).padding(.bottom, 8).allowsHitTesting(false)
                }
                .environment(\.appEnv, environment)
                .id(id)
                .mapExperienceSheetChrome(presentation: presentation)
                .presentationDragIndicator(.visible)
        }
    }
    @ViewBuilder private func cardContents(_ vp:MapCameraViewport)->some View {
        switch card {
        case .road(let id): roadCard(id)
        case .ownerPlaceHistory(_, let owner):
            if let place = focusedOwnerHistoryPin?.ownerVisitHistory(ownerID: owner) {
                OwnerPlaceHistoryCard(place: place, isExpanded: presentation.isExpanded,
                                      onCollapsedTap: presentation.expand, userProvider: environment.user(for:))
                    .environment(\.appEnv, environment)
                    .mapExperienceSheetChrome(presentation: presentation)
                    .presentationDragIndicator(.visible)
            }
        case .visits(let seq):
            let id=Binding<UUID>(get:{selected ?? seq.first},set:{ select($0,in:seq,viewport:vp) })
            MapExperienceCapsule(pager:seq.pager,selection:id,isExpanded:presentation.isExpanded,
                usesUpdatedPOIStyle:true,poiBrowsingUserID:postOwnerID,
                onCollapsedTap:presentation.expand,journeyProvider:ownerBubble(for:),userProvider:seq.userProvider,
                onJourneyAvatarStackTap: isGuestPreview ? nil : { openedBubble = $0 })
            .environment(\.personalPOIHistoryChronological,true)
            .environment(\.privateCheckInViewerID, isGuestPreview ? nil : environment.currentUser.id)
            .environment(\.allowsPersonalPOIPinning,!isGuestPreview)
            .environment(\.allowsOriginalPostCaptionEdit,false)
            .environment(\.experienceLiveMediaHydrationEnabled, !previewingSelf)
            .environment(\.appEnv, previewingSelf ? .detachedReaderPreview : environment)
            .accessibilityIdentifier("profile.map.memory-card")
            .id(presentation.contentRevision)
            .mapExperienceSheetChrome(presentation:presentation)
            .interactiveDismissDisabled(presentation.isExpanded)
        case .notebook(let entry, let store):
            notebookCard(entry, store: store, viewport: vp)
        case .bookmark(_, let place):
            SavedPlaceHistoryCard(place: place, isExpanded: presentation.isExpanded,
                                  onCollapsedTap: presentation.expand, userProvider: environment.user(for:))
                .environment(\.appEnv,environment)
                .mapExperienceSheetChrome(presentation:presentation)
                .presentationDragIndicator(.visible)
        case nil: EmptyView()
        }
    }
    private func notebookCard(_ entry: ProfileEntry, store: MapPostStore, viewport: MapCameraViewport) -> some View {
        let bubble = currentEntry.flatMap { OwnerMapPostBubbleRead(entry: $0, guestView: isGuestPreview, in: environment) }
        return MapEditablePostCard(store: store, isExpanded: presentation.isExpanded,
            drag: ownerTools != nil ? ownerPinDrag : nil, includesOriginalPosts: true,
            originalProvider: profileOriginal, listPostIDs: listPostIDs,
            ownerNotebook: ownerTools == nil ? nil : environment.mapPostNotebook,
            journeyProvider: ownerBubble(for:), userProvider: environment.user(for:),
            onOpenBubble: { if !isGuestPreview { openedBubble = $0 } }, onExpand: presentation.expand,
            onClose: { cardPresented.wrappedValue = false })
            .inMapSheet(detent: presentation.nativeDetentSelection())
            .id(entry.id)
            .environment(\.appEnv, previewingSelf ? .detachedReaderPreview : environment)
            .environment(\.allowsOriginalPostCaptionEdit, false)
            .environment(\.experienceLiveMediaHydrationEnabled, !previewingSelf)
            .environment(\.ownerMapPostBubbleRead, bubble)
            .onReceive(store.$selectedID.removeDuplicates()) { id in
                guard card?.notebookStore === store, selected != id else { return }
                selected = id
                guard !ownerPinDrag.isActive, let id, let next = postEntry(id) else { return }
                follow(next, viewport: viewport, animated: true)
            }
    }
    private func compactFraction(for kind: ProfileKind) -> CGFloat {
        kind == .post ? ProfileCardPagingLayout.postFraction : ProfileCardPagingLayout.poiFraction
    }
    private func cardViewport(_ base: MapCameraViewport, for kind: ProfileKind) -> MapCameraViewport {
        .init(size: base.size, topInset: base.topInset,
              bottomInset: base.bottomInset + base.size.height * compactFraction(for: kind))
    }
    private func ownerBubble(for id: UUID) -> JourneyPost? {
        guard !isGuestPreview else { return nil }
        let archive = environment.myMapArchive
        return archive.privateBubbleCatalog.first { $0.id == id }
            ?? archive.legacyJourneyCatalog.first { $0.id == id }
    }

    private func select(_ id:UUID,in seq:ProfileVisitSequence,viewport:MapCameraViewport) {
        guard id != selected, let next=seq.stops[id], next.entry.coordinate != nil else {return}
        let old=selected.flatMap{seq.stops[$0]?.pinID}; selected=id
        presentation.configureCompactDetent(.fraction(compactFraction(for:next.entry.kind)))
        guard old != next.pinID else { return }
        follow(next.entry, viewport: viewport, animated: !presentation.isExpanded)
    }
    private func follow(_ entry: ProfileEntry, viewport: MapCameraViewport, animated: Bool) {
        guard let c = entry.coordinate else { return }
        let viewport = cardViewport(viewport, for: entry.kind)
        let span = entry.post.map { max($0.radiusMeters, 3500) * 2 } ?? 3600
        let target = MKCoordinateRegion(center: c, latitudinalMeters: span, longitudinalMeters: span)
        if !animated {
            flight.cancelActiveTransition()
            let framed=viewport.framed(target); currentRegion=framed; position = .region(framed)
        } else {
            flight.handleRegionChange(currentRegion:currentRegion,targetRegion:target,
                cause:entry.kind == .visit ? .poi : .real,viewport:viewport,cameraPosition:$position) { currentRegion=$0 }
        }
    }
    private func closeFocusedCard() {
        guard returnToList else {
            presentation.dismiss(preservingDetent: true)
            return
        }
        // Back from a row leaves the map and sheet as one destination.
        // The original grid is already mounted underneath.
        var exit = Transaction()
        exit.disablesAnimations = true
        withTransaction(exit) {
            presentation.dismiss(preservingDetent: true)
            finishSelection()
        }
    }

    private func finishSelection() {
        guard let closing = card else { return }
        let lastPost = listPostID
        listPostIDs = nil
        card = nil  // A later native onDismiss must not close the notebook twice.
        flight.cancelActiveTransition()
        if returnToList {
            returnToList = false
            onBackToList(lastPost)
        } else {
            selected=nil; request=nil
            if let saved=overviewPosition { position=saved }
            overviewPosition=nil; onFocusChange(false, false)
        }
        closing.notebookStore?.close()
    }
}

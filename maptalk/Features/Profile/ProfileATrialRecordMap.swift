import Combine
import MapKit
import SwiftUI

extension CLLocationCoordinate2D {
    var mapPinOverlapKey: SIMD2<Int> {
        .init(Int((latitude * 1_000_000).rounded()), Int((longitude * 1_000_000).rounded()))
    }
}

/// A list chooses the starting entry and swipe sequence, never the map's pins.
struct ProfileATrialFocusRequest: Identifiable {
    let id = UUID()
    let entry: ProfileATrialEntry
    let queue: [ProfileATrialEntry]
}

/// A friend preview is not another signed-in account. Native card controls
/// must not read/write the owner's saved flags, visit counts or caption editor.
@MainActor
private final class TrialGuestServices: LocationService, NotificationService, POIRepository, ActivePOIRepository, RealRepository {
    let authorization = CurrentValueSubject<CLAuthorizationStatus,Never>(.denied)
    let location = CurrentValueSubject<CLLocation?,Never>(nil)
    func requestWhenInUse() {}
    func postLocal(_ title:String, body:String) {}
    func near(_ coordinate:CLLocationCoordinate2D)->AnyPublisher<[RatedPOI],Never> { Just([]).eraseToAnyPublisher() }
    func active(in region:MKMapRect?)->AnyPublisher<[RatedPOI],Never> { Just([]).eraseToAnyPublisher() }
    func active(in region:MKMapRect?)->AnyPublisher<[RealPost],Never> { Just([]).eraseToAnyPublisher() }

    static let environment: AppEnvironment = {
        let none = TrialGuestServices()
        return AppEnvironment(build: .init(configuration:.debug, featureFlags:[]), location:none,
            notifications:none, activePOIRepo:none, poiRepo:none, realRepo:none,
            myMapArchive:MyMapArchiveStore(currentUserID:UUID(), startsEmpty:true))
    }()
}

extension AppEnvironment {
    /// Render an existing card without giving its profile, comments or media
    /// controls a route to the signed-in account, location or backend.
    static var detachedReaderPreview: AppEnvironment { TrialGuestServices.environment }
}

@MainActor
private struct TrialMemorySequence {
    struct Stop { let entry: ProfileATrialEntry; let pinID: String }
    let pager: ExperienceDetailView.SequencePager
    let groups: [PostPlaceGroup]
    let stops: [UUID:Stop]
    let first: UUID
    let userProvider: (UUID) -> User?

    init?(starting entry: ProfileATrialEntry, queue: [ProfileATrialEntry],
          index: ProfileATrialMapIndex, environment: AppEnvironment, isGuestPreview:Bool) {
        var items: [ExperienceDetailView.SequencePager.Item] = []
        var stops: [UUID:Stop] = [:], posts: [RealPost] = []
        var authors = Set<UUID>()
        var first: UUID?
        for row in queue {
            guard let pin = index.pin(for: row.id) else { continue }
            let id: UUID
            let mode: ExperienceDetailView.Mode
            switch row.kind {
            case .post:
                guard let post = row.post else { continue }
                id = post.id; mode = .real(post,environment.user(for:post.userId))
                if isGuestPreview {
                    authors.insert(post.userId); authors.formUnion(post.likes)
                    for comment in post.comments {
                        authors.insert(comment.userId); authors.formUnion(comment.replies.map(\.userId))
                    }
                }
                posts.append(post)
            case .visit:
                guard let visit = row.checkIn, var poi = row.poi else { continue }
                poi.checkIns = [visit]; poi.media = visit.media; poi.comments = []
                if isGuestPreview { authors.insert(visit.userId) }
                id = visit.id; mode = .poi(poi)
            case .saved: continue
            }
            guard stops[id] == nil else { continue }
            if row.id == entry.id { first = id }
            stops[id] = Stop(entry:row,pinID:pin.id)
            items.append(.init(id:id,mode:mode))
        }
        guard let first else { return nil }
        self.first=first; self.stops=stops
        var pager = ExperienceDetailView.SequencePager(items: items)
        if !isGuestPreview, entry.kind == .visit, posts.isEmpty {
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
        groups = PostPlaceGrouping.groups(posts,mode:.aggregate)
        if isGuestPreview {
            let people = authors.reduce(into:[UUID:User]()) { $0[$1] = environment.user(for:$1) }
            userProvider = { people[$0] }
        } else {
            userProvider = environment.user(for:)
        }
    }
}

@MainActor
struct ProfileATrialUnifiedMap: View {
    private typealias Pin = ProfileATrialMapIndex.Pin
    private struct AnnotationPoint: Identifiable {
        let pins: [Pin]
        var pin: Pin { pins[0] }
        var id: String { pin.id }
    }
    private enum Card {
        case memory(TrialMemorySequence)
        case ownerPlaceHistory(pinID: String, ownerID: UUID)
        case notebook(ProfileATrialEntry, MapEditablePostPreviewStore)
        case bookmark(ProfileATrialEntry, RatedPOI)
        case road(UUID)

        var notebookStore: MapEditablePostPreviewStore? {
            if case .notebook(_, let store) = self { return store }
            return nil
        }
    }
    private let index: ProfileATrialMapIndex
    private let mapPoints: [AnnotationPoint]
    private let ownerSnapshot: MapEditablePostMapSnapshot
    private let overlappingPosts: [MapEditablePostRecord]
    @State private var ownerPinDrag = MapEditablePostPinDrag()
    @State private var editSession: MapEditablePostPreviewStore?
    private let acceptLayout: (MapEditablePostMapSnapshot, MapEditablePostMapSnapshot) -> Void
    /// The general browse queue stays chronological. An owner's POI pin opens
    /// the selected place's history instead; bookmarks are never story stops.
    private let mapMemories: [ProfileATrialEntry]
    private let inventory: String
    let environment: AppEnvironment
    let isGuestPreview: Bool
    let usesTopBackButton: Bool
    let postOwnerID: UUID?
    let ownerTools: ((Binding<Bool>, Binding<Bool>) -> ProfileOwnerMapTools)?
    @State private var filterRequested = false
    // A Post inspected on the map is a selection, not a navigation destination.
    private var onPostMap: Bool { postOwnerID != nil && (card == nil || currentEntry?.post != nil) }
    let folderNames: [UUID: String]
    private var editingPosts: Bool { ownerTools != nil && ownerPinDrag.isEditingMap }
    private var hasPostFolder: Bool { postOwnerID != nil && ownerPinDrag.openFolderID != nil }
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Binding var request: ProfileATrialFocusRequest?
    let onLeaveOverview: (MapCameraPosition) -> Void
    let onBackToList: (String?) -> Void
    let onFocusChange: (_ hasCard: Bool, _ preservesViewport: Bool) -> Void
    @State private var card: Card?
    @State private var openedBubble: JourneyPost?
    @State private var selected: UUID?
    @State private var postTimeline: [MapEditablePostRecord]?
    @State private var returnToList = false
    @State private var position: MapCameraPosition = .automatic
    @State private var didChooseInitialViewport = false
    @State private var overviewPosition: MapCameraPosition?
    @State private var currentRegion: MKCoordinateRegion?
    @State private var actualCamera: MapCamera?
    @StateObject private var flight = MyMapFlightController()
    @StateObject private var presentation = MapExperiencePresentation(compactDetent:.fraction(ProfileCardPagingLayout.poiFraction),
                                                                       keepsSheetMountedOnSelection:true)

    init(entries:[ProfileATrialEntry], environment:AppEnvironment, isGuestPreview:Bool, usesTopBackButton:Bool, postOwnerID: UUID?,
         ownerTools: ((Binding<Bool>, Binding<Bool>) -> ProfileOwnerMapTools)?,
         acceptLayout: @escaping (MapEditablePostMapSnapshot, MapEditablePostMapSnapshot) -> Void, folderNames: [UUID: String],
         request:Binding<ProfileATrialFocusRequest?>, initialViewport: MapCameraPosition?,
         onLeaveOverview: @escaping (MapCameraPosition) -> Void, onBackToList: @escaping (String?) -> Void,
         onFocusChange:@escaping (Bool, Bool)->Void = { _, _ in }) {
        self.environment=environment; self.isGuestPreview=isGuestPreview; self._request=request
        self.usesTopBackButton = usesTopBackButton
        self.postOwnerID = postOwnerID
        self.ownerTools = isGuestPreview ? nil : ownerTools
        self.acceptLayout = acceptLayout
        self.folderNames = folderNames
        self.onLeaveOverview=onLeaveOverview
        _position = State(initialValue: initialViewport ?? .automatic)
        _didChooseInitialViewport = State(initialValue: initialViewport != nil)
        self.onBackToList=onBackToList; self.onFocusChange=onFocusChange
        let privatePlaces: Set<UUID> = !isGuestPreview && environment.myMapArchive.currentUserID == environment.currentUser.id
            ? environment.myMapArchive.knownPrivateOnlyPOIIDs { environment.backend?.canonicalPlaceID(for: $0) ?? $0 } : []
        let index=ProfileATrialMapIndex(entries:entries, privateOnlyOwnerPlaceIDs: privatePlaces,
                                        roadOwnerID: isGuestPreview ? nil : environment.currentUser.id)
        self.index=index
        mapMemories=index.pins.flatMap(\.memories).sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
        // An exact overlap of unrelated pins is a hit-testing problem, not a
        // shared place: let the native menu disambiguate without moving either.
        let collocated=Dictionary(grouping:index.pins) {
            $0.coordinate.mapPinOverlapKey
        }
        // Keep the same bottom-anchored home annotations mounted across Browse → Edit → Done.
        // Unrelated, exactly overlapping pins still use the existing disambiguation menu.
        var records: [MapEditablePostRecord] = []
        var overlapping: [MapEditablePostRecord] = []
        var points: [AnnotationPoint] = []
        for pin in index.pins {
            let pins = collocated[pin.coordinate.mapPinOverlapKey] ?? [pin]
            if let owner = postOwnerID, pin.kind == .post,
               let post = pin.representative.post, post.userId == owner {
                let group = MapEditablePostPreviewStore.layoutRecords(pin.memories.compactMap(\.post),
                    at: post.locationID ?? post.id, owner: owner)
                if pins.count == 1, !group.isEmpty {
                    records.append(contentsOf: group)
                    continue
                }
                overlapping.append(contentsOf: group)
            }
            // The index is sorted by ID. Emit one menu for each exact overlap.
            if pin.id == pins.first?.id { points.append(AnnotationPoint(pins: pins)) }
        }
        ownerSnapshot = records.isEmpty ? .empty : .layoutPreview(records)
        overlappingPosts = overlapping
        mapPoints = points
        var p=0,v=index.roads.count,s=0
        for pin in index.pins { for entry in pin.members {
            switch entry.kind { case .post:p+=1; case .visit:v+=1; case .saved:s+=1 }
        }}
        inventory="posts=\(p);visits=\(v);saved=\(s)"
    }

    private var listPostID: String? {
        guard postTimeline != nil, let selected else { return nil }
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
            if !presented, presentation.isPresented, postTimeline != nil, !editingPosts {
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
                } else if usesTopBackButton || card != nil {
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
                if onPostMap, let ownerTools, let editor = postEditor {
                    ownerTools(editor.editing, mapFilters)
                        .disabled(ownerPinDrag.isActive)
                        .padding(.trailing, 15).padding(.top, 8)
                }
            }
            .overlay(alignment: .bottom) {
                if editingPosts && !hasPostFolder && card == nil {
                    Text(index.pins.contains { $0.kind == .post } ? "Drag a Post to move it" : "No Posts to move")
                        .font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule()).padding(.bottom, 18)
                        .allowsHitTesting(false)
                } else if !usesTopBackButton && card == nil && request == nil {
                    ArchiveMapListToggle(isMap: true, action: leaveOverview)
                    .accessibilityIdentifier("profile-a.return-list")
                    .accessibilityValue(inventory)
                    .padding(.bottom, 18)
                }
            }
            .onChange(of:request?.id,initial:true) { _, _ in
                guard let r=request else { return }
                didChooseInitialViewport=true
                if let editor = postEditor, r.entry.kind == .post {
                    let posts = index.ownerPostTimeline(r.queue, owner: editor.ownerID)
                    guard let start = posts.first(where: { $0.id == r.entry.id }), let post = start.post,
                          let center = start.coordinate else { onBackToList(nil); return }
                    let store = editor.store()
                    let records = Dictionary(uniqueKeysWithValues: store.records.map { ($0.id, $0) })
                    guard records[post.id] != nil else { onBackToList(nil); return }
                    let order = posts.compactMap { $0.post.flatMap { records[$0.id] } }
                    previewPost(post.id, store: store, order: order)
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
            .onChange(of: mapMemories.compactMap { $0.post?.id }) { _, _ in
                guard postOwnerID != nil, !editingPosts else { return }
                if card?.notebookStore != nil { closeFocusedCard() }
                ownerPinDrag.closeFolder()
                editSession = nil
            }
            .onChange(of: hasPostFolder) { _, open in
                if !open && !editingPosts && card?.notebookStore == nil { editSession = nil }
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
    private var postEditor: MapPostEditor? {
        guard let owner = postOwnerID else { return nil }
        func source() -> MapEditablePostPreviewStore {
            if let session = editSession { return session }
            // Reuse the marker records. Overlapping Posts join only the editor's inventory.
            let records = overlappingPosts.isEmpty ? ownerSnapshot.records : ownerSnapshot.records + overlappingPosts
            let session = MapEditablePostPreviewStore.layoutSession(owner: owner, records: records, names: folderNames)
            editSession = session
            return session
        }
        return MapPostEditor(drag: ownerPinDrag, ownerID: owner, editingEnvironment: ownerTools == nil ? nil : environment,
            snapshot: { editSession?.mapObservation.snapshot ?? ownerSnapshot },
            store: source,
            enabled: { onPostMap && (isGuestPreview || environment.currentUser.id == owner) },
            sheetVisible: { card != nil }, expanded: { card != nil && presentation.isExpanded },
            previewID: { selected },
            preview: { id, _ in previewPost(id, store: source()) },
            dismissPreview: closeFocusedCard,
            beforeLift: { postTimeline = nil; flight.cancelActiveTransition() },
            beforeOpen: { _ in
                flight.cancelActiveTransition()
                if card != nil { closeFocusedCard() }
                return true
            },
            didFinish: {
                if card?.notebookStore == nil { editSession = nil }
            },
            didChange: acceptLayout)
    }

    private func archiveMap(_ vp: MapCameraViewport, frame: CGRect) -> some View {
        let editor = postEditor
        let top = frame.minY + 50
        return MapReader { proxy in
            Map(position:$position, interactionModes: ownerPinDrag.isActive ? [] : .all) {
                if !index.roads.isEmpty {
                    RecordedRoadLayer(roads: index.roads, selectedID: focusedRoadID,
                                      offersAccessiblePlayback: voiceOverEnabled) { id in
                        openRoadLine(id, viewport: vp)
                    }
                }
                if let editor { editor.annotations(highlight: highlightedPostLocation) }
                if editingPosts {
                    ForEach(index.pins.filter { $0.kind != .post }) { pin in
                        Annotation("", coordinate: pin.coordinate) {
                            marker(pin).opacity(0.4).allowsHitTesting(false)
                        }
                        .annotationTitles(.hidden)
                    }
                } else {
                    ForEach(mapPoints) { point in
                        Annotation("", coordinate: point.pin.coordinate) { annotation(point,vp) }
                            .annotationTitles(.hidden)
                    }
                }
            }
            .mapStyle(.standard(elevation:.flat))
            .mapControls {}
            .gesture(editor?.hold(proxy: proxy, frame: frame, top: top)
                ?? MapPostCreationLongPress(isEnabled: false, onBegan: { _, _, _ in }))
            .overlay {
                if let editor {
                    editor.overlay(proxy: proxy, frame: frame, top: top)
                    editor.folder
                }
            }
            .background { if let editor { editor.outsideTap } }
            .accessibilityIdentifier("profile-a.unified-map")
            .onMapCameraChange(frequency:.onEnd) { context in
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
    private func postEntry(_ id: UUID) -> ProfileATrialEntry? {
        let key = "post:" + id.uuidString
        return index.pin(for: key)?.members.first { $0.id == key }
    }
    private func profileOriginal(_ id: UUID) -> RealPost? {
        guard let entry = postEntry(id), let post = entry.post, post.userId == postOwnerID,
              !isGuestPreview || (!entry.isPrivate && post.visibility != .privateOnly) else { return nil }
        return post
    }
    private var currentEntry: ProfileATrialEntry? {
        switch card {
        case .memory(let seq): return selected.flatMap{seq.stops[$0]?.entry}
        case .ownerPlaceHistory: return focusedOwnerHistoryPin?.representative
        case .notebook(let entry, _): return selected.flatMap(postEntry) ?? entry
        case .bookmark(let entry, _): return entry
        case .road(let id): return index.roadEntries[id]
        case nil: return nil
        }
    }
    private func label(_ pin:Pin)->String {
        let type = pin.kind == .post ? "Post" : (pin.kind == .saved ? "Saved" : "POI")
        let name = type + " · " + (pin.representative.post?.locationName ?? pin.representative.title)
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
                        Label(label(pin),systemImage:pin.kind == .post ? "photo" : pin.kind == .saved ? "bookmark":"mappin")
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
            if let post=pin.representative.post {
                PostPlaceMapMarker(post:post,count:pin.memoryCount,isSelected:active)
            } else if !isGuestPreview, !pin.representative.isGuestProjection,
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
    private var highlightedPostLocation: UUID? { card?.notebookStore?.selectedRecord?.locationID }

    private func previewPost(_ id: UUID, store: MapEditablePostPreviewStore, order: [MapEditablePostRecord]? = nil) {
        guard let entry = postEntry(id), profileOriginal(id) != nil else { return }
        flight.cancelActiveTransition()
        postTimeline = order
        store.select(id)
        guard store.selectedID == id, card?.notebookStore !== store else { return }
        overviewPosition = nil
        didChooseInitialViewport = true
        selected = id
        card = .notebook(entry, store)
        onFocusChange(true, true)
        presentation.configureCompactDetent(.fraction(ProfileCardPagingLayout.postFraction))
        presentation.presentNewContent()
    }

    private func openPin(_ pin:Pin,_ vp:MapCameraViewport) {
        guard !editingPosts else { return }
        if pin.kind == .post, let post = pin.representative.post, let editor = postEditor {
            editor.select(post.id)
            return
        }
        // Re-tapping the active pin must not rewind the visit/post under it.
        if focusedOwnerHistoryPin?.id == pin.id { return }
        let focusedMember=currentEntry.flatMap { entry in pin.memories.first { $0.id == entry.id } }
        guard let target=focusedMember ?? pin.memories.first ?? pin.members.first else { return }
        show(target,queue:mapMemories,list:false,viewport:vp)
    }
    private func show(_ e:ProfileATrialEntry,queue:[ProfileATrialEntry],list:Bool,viewport:MapCameraViewport) {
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
        } else if list, !isGuestPreview, !e.isGuestProjection, let post = e.post,
                  post.userId == environment.currentUser.id {
            // A row in My Posts opens *that record*, not the most recent
            // sibling on its pin. The overview map keeps its mixed browse queue.
            if (post.visibility == .privateOnly || environment.backend != nil),
               environment.mapPostNotebook.openProfilePost(post, environment: environment) {
                next = .notebook(e, environment.mapPostNotebook)
            } else {
                // Read shared originals in their normal Post pager. Swiping a
                // shared Post must not turn a private notebook entry into a slide.
                let shared = post.visibility == .privateOnly ? [e] : queue.filter {
                    guard let sibling = $0.post else { return false }
                    return sibling.userId == post.userId && sibling.visibility != .privateOnly
                }
                guard let seq = TrialMemorySequence(starting:e,queue:shared,index:index,environment:environment,
                                                    isGuestPreview:false) else { return }
                next = .memory(seq)
            }
        } else {
            guard let seq = TrialMemorySequence(starting:e,queue:queue,index:index,environment:environment,
                                                isGuestPreview:isGuestPreview) else { return }
            next = .memory(seq)
        }
        // Tapping a landmark already on my map is inspection, not navigation.
        // Leave the camera binding alone, including when dismissing after a pan.
        let preservesViewport: Bool
        switch next {
        case .ownerPlaceHistory, .bookmark: preservesViewport = !list && !isGuestPreview
        default: preservesViewport = false
        }
        postTimeline = nil
        if card == nil { returnToList = list }
        if preservesViewport {
            overviewPosition = nil
            didChooseInitialViewport = true
        } else if !returnToList, overviewPosition == nil {
            overviewPosition = actualCamera.map { .camera($0) } ?? position
        }
        onFocusChange(true, preservesViewport)
        if card?.notebookStore !== next.notebookStore { card?.notebookStore?.close() }
        flight.cancelActiveTransition()
        card=next
        switch next {
        case .memory(let seq): selected = seq.first
        case .notebook(let entry, _): selected = entry.post?.id
        default: selected = nil
        }
        if !preservesViewport { frameEntry(e, center: c, viewport: viewport) }
        presentation.configureCompactDetent(.fraction(compactFraction(for:e.kind)))
        presentation.presentNewContent()
    }
    private func frameEntry(_ entry: ProfileATrialEntry, center: CLLocationCoordinate2D, viewport: MapCameraViewport) {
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
        case .memory(let seq):
            let id=Binding<UUID>(get:{selected ?? seq.first},set:{ select($0,in:seq,viewport:vp) })
            MapExperienceCapsule(pager:seq.pager,selection:id,isExpanded:presentation.isExpanded,
                usesClassicPostPreview:true,usesUpdatedPOIStyle:true,poiBrowsingUserID:environment.currentUser.id,
                onCollapsedTap:presentation.expand,journeyProvider:ownerBubble(for:),userProvider:seq.userProvider,
                onJourneyAvatarStackTap: isGuestPreview ? nil : { openedBubble = $0 },
                postPlaceGroups:seq.groups)
            .environment(\.ownerMapPostBubbleRead, ownerBubbleRead(in: seq))
            .environment(\.personalPOIHistoryChronological,true)
            .environment(\.privateCheckInViewerID, isGuestPreview ? nil : environment.currentUser.id)
            .environment(\.allowsPersonalPOIPinning,!isGuestPreview)
            .environment(\.allowsOriginalPostCaptionEdit,false)
            .environment(\.experienceLiveMediaHydrationEnabled,!isGuestPreview)
            .environment(\.appEnv,isGuestPreview ? TrialGuestServices.environment : environment)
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
    private func notebookCard(_ entry: ProfileATrialEntry, store: MapEditablePostPreviewStore, viewport: MapCameraViewport) -> some View {
        let onMap = postOwnerID != nil
        let original: ((UUID) -> RealPost?)? = onMap ? { id in profileOriginal(id) } : nil
        let bubble: OwnerMapPostBubbleRead? = onMap ? currentEntry.flatMap {
            OwnerMapPostBubbleRead(entry: $0, guestView: isGuestPreview, in: environment)
        } : nil
        return MapEditablePostCard(store: store, isExpanded: presentation.isExpanded,
            drag: ownerTools != nil ? ownerPinDrag : nil, includesOriginalPosts: onMap,
            profileStartingPost: onMap ? nil : entry.post, originalProvider: original, orderedPosts: postTimeline,
            managesOriginals: ownerTools != nil,
            journeyProvider: ownerBubble(for:), userProvider: environment.user(for:),
            onOpenBubble: { if !isGuestPreview { openedBubble = $0 } }, onExpand: presentation.expand, onClose: closeFocusedCard)
            .inMapSheet(detent: presentation.nativeDetentSelection())
            .id(entry.id)
            .environment(\.appEnv, isGuestPreview ? .detachedReaderPreview : environment)
            .environment(\.allowsOriginalPostCaptionEdit, false)
            .environment(\.experienceLiveMediaHydrationEnabled, !isGuestPreview)
            .environment(\.ownerMapPostBubbleRead, bubble)
            .onReceive(store.$selectedID.removeDuplicates()) { id in
                guard card?.notebookStore === store, selected != id else { return }
                let previous = selected
                selected = id
                guard postTimeline != nil, let id, let next = postEntry(id),
                      let old = previous.flatMap(postEntry),
                      index.pin(for: old.id)?.id != index.pin(for: next.id)?.id else { return }
                follow(next, viewport: viewport, animated: true)
            }
    }
    private func compactFraction(for kind: ProfileATrialKind) -> CGFloat {
        kind == .post ? ProfileCardPagingLayout.postFraction : ProfileCardPagingLayout.poiFraction
    }
    private func cardViewport(_ base: MapCameraViewport, for kind: ProfileATrialKind) -> MapCameraViewport {
        .init(size: base.size, topInset: base.topInset,
              bottomInset: base.bottomInset + base.size.height * compactFraction(for: kind))
    }
    private func ownerBubble(for id: UUID) -> JourneyPost? {
        guard !isGuestPreview else { return nil }
        let archive = environment.myMapArchive
        return archive.privateBubbleCatalog.first { $0.id == id }
            ?? archive.legacyJourneyCatalog.first { $0.id == id }
    }

    private func ownerBubbleRead(in seq: TrialMemorySequence) -> OwnerMapPostBubbleRead? {
        // The pager keeps its original order, but the selected owner's draft may
        // have been edited or removed since it opened. Use its current map row.
        guard !isGuestPreview, let stop = seq.stops[selected ?? seq.first], stop.entry.kind == .post,
              let row = index.pin(for: stop.entry.id)?.members.first(where: { $0.id == stop.entry.id })
        else { return nil }
        return OwnerMapPostBubbleRead(entry: row, guestView: isGuestPreview, in: environment)
    }
    private func select(_ id:UUID,in seq:TrialMemorySequence,viewport:MapCameraViewport) {
        guard id != selected, let next=seq.stops[id], next.entry.coordinate != nil else {return}
        let old=selected.flatMap{seq.stops[$0]?.pinID}; selected=id
        presentation.configureCompactDetent(.fraction(compactFraction(for:next.entry.kind)))
        guard old != next.pinID else { return }
        follow(next.entry, viewport: viewport, animated: !presentation.isExpanded)
    }
    private func follow(_ entry: ProfileATrialEntry, viewport: MapCameraViewport, animated: Bool) {
        guard !hasPostFolder, let c = entry.coordinate else { return }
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
        postTimeline = nil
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
        if !editingPosts && !hasPostFolder { editSession = nil }
    }
}

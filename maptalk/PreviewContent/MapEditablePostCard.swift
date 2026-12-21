import SwiftUI
import Combine
import CoreLocation
import PhotosUI

/// The editor owns the Post, never sheet presentation or dismissal.
struct MapEditablePostCard: View {
    /// Only an explicit Edit buffers changes. Drafts write directly to their store.
    private struct Revision {
        let original: MapEditablePostRecord
        var value: MapEditablePostRecord
        var hasChanges: Bool { !PrivateMapPostSyncQueue.sameContent(original, value) }
    }

    @ObservedObject var store: MapPostStore
    private let sheet: PostSheetContent
    let embeddedInPager: Bool
    let drag: MapEditablePostPinDrag?
    /// List filters narrow the live timeline without copying its content or order.
    let listPostIDs: Set<UUID>?
    typealias Original = (post: RealPost, isPrivate: Bool)
    let originalProvider: ((UUID) -> Original?)?
    @ObservedObject private var notebook: MapPostStore
    private var managesOriginals: Bool { notebook !== store }
    let journeyProvider: (UUID) -> JourneyPost?
    let userProvider: (UUID) -> User?
    let onOpenBubble: (JourneyPost) -> Void
    let onPublished: (MapEditablePostRecord) -> Void
    let onClose: () -> Void

    @Environment(\.postCardPalette) private var palette
    @Environment(\.appEnv) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var audienceMenuGutter: CGFloat = 78
    private enum Field: Hashable { case title(UUID), caption(UUID) }
    @FocusState private var focusedField: Field?
    @State private var showsPhotoPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var pickerRecordID: UUID?
    @State private var replacingMediaID: UUID?
    @State private var compactCanvas: CGSize?
    @State private var pagerID: UUID?
    /// Only used to commit a completed horizontal swipe. Never disable the
    /// visible card just because a scroll view reported a transient phase.
    @State private var swipePageIDs: [UUID]?
    @State private var showsSyncIssue = false
    @State private var publicationIssue: String?
    @State private var revision: Revision?
    @State private var confirmation: MapPostConfirmation?
    @Environment(\.postCompactViewportSize) private var parentViewport
    @State private var saving = false
    @State private var photoSession: MapNotebookPhotoSession?
    @State private var albumZone = PostAlbumDropZone()
    @State private var liftedPhoto: UUID?
    @State private var albumRemoval: AlbumRemoval?
    @State private var viewerReplacement: (record: UUID, photo: UUID)?
    @Environment(\.scenePhase) private var albumScenePhase
    private struct AlbumRemoval {
        let owner: UUID
        let record: UUID
        let photo: MapEditablePostPhoto
    }

    init(store: MapPostStore, sheet: PostSheetContent, embeddedInPager: Bool = false,
         drag: MapEditablePostPinDrag? = nil,
         originalProvider: ((UUID) -> Original?)? = nil, listPostIDs: Set<UUID>? = nil,
         ownerNotebook: MapPostStore? = nil,
         journeyProvider: @escaping (UUID) -> JourneyPost? = { _ in nil },
         userProvider: @escaping (UUID) -> User? = { _ in nil },
         onOpenBubble: @escaping (JourneyPost) -> Void = { _ in },
         onPublished: @escaping (MapEditablePostRecord) -> Void = { _ in },
         onClose: @escaping () -> Void) {
        self.store = store
        self.sheet = sheet
        self.embeddedInPager = embeddedInPager
        self.drag = drag
        self.originalProvider = originalProvider
        self.notebook = ownerNotebook ?? store
        self.listPostIDs = listPostIDs
        self.journeyProvider = journeyProvider
        self.userProvider = userProvider
        self.onOpenBubble = onOpenBubble
        self.onPublished = onPublished
        self.onClose = onClose
        _pagerID = State(initialValue: store.selectedID)
    }

    private var isTyping: Bool { focusedField != nil }
    private var isExpanded: Bool { sheet.expanded }

    private var canPage: Bool { revision == nil && !saving && !isCardLiftActive }

    private var exitPolicy: PostExit {
        if isCardLiftActive || confirmation != nil || (revision != nil && saving) { return .blocked }
        guard let revision else { return .free }
        let id = revision.value.id
        return revision.hasChanges || albumRemoval != nil || store.importingRecordIDs.contains(id)
            ? .unsaved(id) : .editing
    }

    private var publishedVideoReachesBottom: Bool {
        // A list swipe can reveal a cover before the selection changes.
        // Keep a single canvas through the swipe; the footer respects the safe inset.
        if revision != nil { return false }
        if originalProvider != nil { return true }
        guard let record = store.selectedRecord, record.photos.count == 1
        else { return false }
        return record.isPlacementOnly || (store.publicationAudience(for: record) ?? .privateOnly) != .privateOnly
    }
    private var isCardLiftActive: Bool { drag?.isCardLift == true }
    private var allowsContentEditing: Bool { originalProvider == nil && drag?.isEditingMap != true }
    private var visibleRecords: [MapEditablePostRecord] {
        if let listPostIDs { return store.records.filter { listPostIDs.contains($0.id) } }
        return originalProvider == nil ? store.recordsAtSelectedPlace : store.records
    }
    private func canEditContent(_ record: MapEditablePostRecord) -> Bool {
        // MyMap edits an owner revision. Placement-only applies to background map writes, not this editor.
        if revision?.value.id == record.id { return true }
        return allowsContentEditing && !record.isPlacementOnly && record.audience == .privateOnly
            && (record.hasAttachedBubble != true || store.canShareOriginalBubble(record))
            && (store.publicationAudience(for: record) ?? .privateOnly) == .privateOnly
    }
    private func canLift(_ record: MapEditablePostRecord) -> Bool {
        revision == nil && drag != nil && !isExpanded && store.selectedID == record.id
    }

    @ViewBuilder
    private func cardPages(_ pages: [MapEditablePostRecord], viewport: CGSize) -> some View {
        let canvas = compactCanvas ?? viewport
        if embeddedInPager, let row = store.selectedRecord {
            postcard(row, canvas: parentViewport ?? canvas)
        } else {
            postPager(pages, canvas: canvas, viewport: viewport)
        }
    }

    private var cardSurface: some View {
        let pages = visibleRecords
        return GeometryReader { safe in
            if store.selectedRecord != nil {
                GeometryReader { geometry in
                    cardPages(pages, viewport: geometry.size)
                        .environment(\.postAlbumBottomBleed, max(0, geometry.size.height - safe.size.height))
                        .onChange(of: geometry.size, initial: true) { _, size in
                            // The expanded sheet reveals this same canvas; it
                            // must not resize every photo during the drag.
                            if !isExpanded, !isTyping, size.width > 0, size.height > 0,
                               compactCanvas == nil || abs((compactCanvas?.width ?? 0) - size.width) > 20 {
                                compactCanvas = size
                            }
                        }
                }
                // Extend the media canvas, keeping the outer content/footer reference unchanged.
                .ignoresSafeArea(.container, edges: publishedVideoReachesBottom ? .bottom : [])
            }
        }
        // Pin the one page control to the sheet's safe bottom, not the scrolling page or its action row.
        .overlay(alignment: .bottom) { notebookFooter(pages) }
        .tint(palette.primary)
        .task { await notebook.preparePublicationActionsIfNeeded() }
        .onChange(of: sheet.discardRequest.wrappedValue) { _, id in
            guard let id, revision?.value.id == id else { return }
            sheet.discardRequest.wrappedValue = nil
            confirmation = .discard
        }
        .onChange(of: store.selectedID) { _, _ in
            endEditing()
            finishAlbumRemoval()
            liftedPhoto = nil
            photoSession = nil
            synchronizeEditingState()
        }
        .onChange(of: allowsContentEditing) { _, _ in
            synchronizeEditingState()
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickerItems,
                      maxSelectionCount: replacingMediaID == nil ? max(1, 9 - ((revision?.value ?? store.selectedRecord)?.photos.count ?? 0)) : 1,
                      selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            importMedia(items)
        }
    }

    private var cardWithAlerts: some View {
        cardSurface.alert("Couldn't add media", isPresented: Binding(
            get: { store.importIssue != nil }, set: { if !$0 { store.importIssue = nil } }
        )) {
            Button("OK", role: .cancel) { store.importIssue = nil }
        } message: {
            Text(store.importIssue ?? "Please choose the photo or video again.")
        }
        .alert("Not synced yet", isPresented: $showsSyncIssue) {
            if notebook.hasSyncConflict {
                Button("Resolve sync conflict") { notebook.resolveSyncConflictKeepingCopies() }
            } else {
                Button("Retry") { notebook.retrySync() }
            }
            Button("Close", role: .cancel) { }
        } message: {
            Text((store.selectedID.flatMap { notebook.syncIssue(for: $0) } ?? "Your changes are still on this phone.")
                 + (notebook.hasSyncConflict
                    ? " Resolving uses the server’s placement for original Posts. Conflicting private edits are kept as separate private copies." : ""))
        }
        .alert("Couldn't update this Post", isPresented: Binding(
            get: { publicationIssue != nil }, set: { if !$0 { publicationIssue = nil } }
        )) {
            Button("OK", role: .cancel) { publicationIssue = nil }
        } message: {
            Text(publicationIssue ?? "Please try again.")
        }
    }

    var body: some View {
        cardBody
            .preference(key: PostExit.self, value: exitPolicy)
            .background {
                if let drag { MapEditablePostSheetFrameReader { drag.sheetFrame = $0 } }
            }
    }

    private var cardBody: some View {
        cardWithAlerts.onDisappear { finishAlbumRemoval() }
        .onChange(of: albumScenePhase) { _, phase in if phase != .active { finishAlbumRemoval() } }
        .task(id: albumRemoval?.photo.id) {
            guard let pending = albumRemoval else { return }
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled, albumRemoval?.photo.id == pending.photo.id { finishAlbumRemoval() }
        }
        .fullScreenCover(item: $photoSession, onDismiss: {
            if let next = viewerReplacement {
                viewerReplacement = nil
                chooseMedia(recordID: next.record, replacing: next.photo)
            }
        }) { session in
            MapNotebookPhotoViewer(session: session, store: store, revision: revision?.value, replace: { media in
                viewerReplacement = (session.id, media); photoSession = nil
            }, remove: { media in
                guard let row = editableRow(session.id), store.selectedID == session.id else { return }
                stageAlbumRemoval(media, from: row); photoSession = nil
            })
        }
        .modifier(MapPostPrompt(target: $confirmation) { action in
            switch action {
            case .discard:
                endEditing()
                onClose()
            case .share(let id, _): applyAudience(.friends, id: id, current: .privateOnly)
            case .delete(let entry): try await deleteOriginal(entry.id)
            }
        })
    }

    private func deleteOriginal(_ id: UUID) async throws {
        guard let selected = store.selectedRecord, selected.id == id,
              managesOriginals || allowsContentEditing else { throw CancellationError() }
        var target = selected
        if managesOriginals {
            guard let original = originalProvider?(id)?.post else { throw CancellationError() }
            target = notebook.records.first(where: { $0.id == id }) ?? selected
            target.audience = MapEditablePostAudience(original.visibility)
        }
        try await notebook.deleteMapOriginal(target, owner: environment.currentUser.id)
        if managesOriginals { onClose(); return }
        focusedField = nil
        if store.selectedID == nil { onClose() }
        else if pagerID != store.selectedID { pagerID = store.selectedID }
    }

    private func postPager(_ pages: [MapEditablePostRecord], canvas: CGSize, viewport: CGSize) -> some View {
        let ids = pages.map(\.id)
        return ScrollViewReader { proxy in
            pageStrip(pages, canvas: canvas, viewport: viewport)
                .onScrollPhaseChange { _, phase, context in
                    updateSwipe(phase, geometry: context.geometry, ids: ids, proxy: proxy)
                }
                .onChange(of: store.selectedID) { _, id in
                    if pagerID != id { pagerID = id }
                }
                .onChange(of: ids, initial: true) { _, visible in
                    guard swipePageIDs == nil else { return } // reconciled on release
                    anchorSelectedPage(in: visible, using: proxy)
                }
                .onChange(of: showsPhotoPicker) { _, shown in
                    swipePageIDs = nil
                    if !shown { anchorSelectedPage(in: ids, using: proxy) }
                }
        }
        .accessibilityIdentifier("maptalk.editable-post.pager")
    }

    private func pageStrip(_ pages: [MapEditablePostRecord], canvas: CGSize, viewport: CGSize) -> some View {
        let initialIndex = pages.firstIndex { $0.id == store.selectedID } ?? 0
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pages) { record in
                    postcard(record, canvas: canvas)
                        .frame(width: viewport.width, height: viewport.height)
                        .clipped()
                        .allowsHitTesting(record.id == store.selectedID)
                        .accessibilityHidden(record.id != store.selectedID)
                        .id(record.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.init(x: pages.count > 1 ? CGFloat(initialIndex) / CGFloat(pages.count - 1) : 0, y: 0),
                             for: .initialOffset)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $pagerID, anchor: .leading)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollDisabled(!canPage)
    }

    private func updateSwipe(_ phase: ScrollPhase, geometry: ScrollGeometry, ids: [UUID], proxy: ScrollViewProxy) {
        switch phase {
        case .interacting:
            swipePageIDs = ids
        case .idle:
            guard let initialIDs = swipePageIDs else { return }
            swipePageIDs = nil
            // The visible records may have changed during the swipe.
            guard initialIDs == ids else { anchorSelectedPage(in: ids, using: proxy); return }
            let width = geometry.containerSize.width
            guard canPage, width > 0, !ids.isEmpty else { return }
            let offset = (geometry.contentOffset.x + geometry.contentInsets.leading) / width
            let id = ids[min(ids.count - 1, max(0, Int(offset.rounded())))]
            if id != store.selectedID { store.select(id) }
        default: break
        }
    }

    @ViewBuilder
    private func notebookFooter(_ pages: [MapEditablePostRecord]) -> some View {
        if revision == nil, !isTyping, !isCardLiftActive, liftedPhoto == nil, albumRemoval == nil, let record = store.selectedRecord {
            VStack(spacing: 3) {
                if managesOriginals || !usesAlbumNotebook(record) { syncStatus(record) }
                if originalProvider == nil, pages.count > 1 {
                    placePostProgress(record, pages: pages)
                        // Keep UIKit's real 44 pt scrub target; only its visual layout slot is compact.
                        .frame(height: 20)
                        .offset(y: 14)
                }
            }
            .padding(.bottom, pages.count > 1 ? 0 : 6)
        }
    }

    @ViewBuilder private func syncStatus(_ row: MapEditablePostRecord) -> some View {
        if notebook.syncIssue(for: row.id) != nil,
           let current = notebook.records.first(where: { $0.id == row.id }),
           notebook.hasUnconfirmedChanges(current) {
            Button { showsSyncIssue = true } label: {
                Label("Not synced", systemImage: "icloud.slash")
                    .font(.caption2).lineLimit(1).foregroundStyle(palette.secondary)
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(palette.background, in: Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("maptalk.editable-post.sync-issue")
        }
    }

    private func anchorSelectedPage(in ids: [UUID], using proxy: ScrollViewProxy) {
        guard let id = store.selectedID, ids.contains(id) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pagerID = id
            proxy.scrollTo(id, anchor: .leading)
        }
    }

    private func usesAlbumNotebook(_ record: MapEditablePostRecord) -> Bool {
        return !record.isPlacementOnly && (store.publicationAudience(for: record) ?? record.audience) == .privateOnly
    }

    private func stageAlbumRemoval(_ id: UUID, from row: MapEditablePostRecord) {
        guard canEditContent(row), store.selectedID == row.id, !store.importingRecordIDs.contains(row.id),
              let photo = row.photos.first(where: { $0.id == id }) else { return }
        finishAlbumRemoval()
        albumRemoval = AlbumRemoval(owner: environment.currentUser.id, record: row.id, photo: photo)
    }

    /// Keep the server asset referenced during Undo. Commit by original identity,
    /// never by the current page/index, and never write across accounts or a publication.
    private func visibleAlbum(_ source: MapEditablePostRecord) -> MapEditablePostRecord {
        guard let pending = albumRemoval, pending.record == source.id, pending.owner == environment.currentUser.id,
              let index = source.photos.firstIndex(where: { $0.id == pending.photo.id ||
                  (pending.photo.url.isFileURL && $0.url == pending.photo.url) }) else { return source }
        var row = source
        row.photos.remove(at: index)
        return row
    }

    private func finishAlbumRemoval() {
        guard let pending = albumRemoval else { return }
        defer { albumRemoval = nil }
        guard let source = editableRow(pending.record), canEditContent(source) else { return }
        let row = visibleAlbum(source)
        guard row.photos.count < source.photos.count else { return }
        write(row)
    }

    private func albumPage(_ source: MapEditablePostRecord) -> some View {
        let row = visibleAlbum(source)
        let editing = canEditContent(row)
        let photos = row.photos
        let caption = PostCaption.visibleText(row.caption)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if editing {
                    notebookTitleField(row)
                } else { Text(row.title ?? row.placeName).font(.title3.weight(.semibold)).lineLimit(1) }
                Spacer(minLength: 0)
                if revision?.value.id == row.id {
                    if originalProvider?(row.id)?.isPrivate ?? (row.audience == .privateOnly) { PostPrivateLock() }
                    Button(action: saveRevision) {
                        Text("Save").font(.body.weight(.semibold)).fixedSize()
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(palette.primary)
                    .accessibilityLabel("Save changes")
                    .disabled(saving || store.importingRecordIDs.contains(row.id))
                } else if allowsContentEditing, let audience = store.publicationAudience(for: row) {
                    publicationMenu(row, audience: audience)
                } else if editing {
                    Text("Publish ↗").font(.subheadline).foregroundStyle(palette.secondary).opacity(0.5)
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .frame(minHeight: 44).padding(.horizontal, 16).padding(.top, 8)
            .gesture(readerLift(for: row))
            PostAlbumNotebookContent(count: photos.count, editing: editing, expanded: isExpanded || isTyping, text: caption ?? "") {
                albumCaption(row, text: caption, editing: editing)
            } grid: { n, side, append in
                albumGrid(row, photos: photos, n: n, side: side, append: append, editing: editing)
            } footer: {
                albumFooter(row, editing: editing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            if row.id == store.selectedID, editing {
                if liftedPhoto != nil {
                    PostAlbumRemoveTarget(zone: albumZone).frame(height: 50)
                        .padding(.horizontal, 14).padding(.bottom, 3).allowsHitTesting(false)
                } else if albumRemoval?.record == row.id {
                    Button("Undo removal") { albumRemoval = nil }.buttonStyle(.bordered)
                        .background(.regularMaterial, in: Capsule()).padding(4)
                }
            }
        }
        .disabled(saving || store.changingPublicationID == row.id)
    }

    @ViewBuilder private func albumCaption(_ row: MapEditablePostRecord, text: String?, editing: Bool) -> some View {
        if editing {
            captionField(row)
            if isExpanded, let issue = PrivatePostTextIssue.issue(in: row) {
                Text(issue.localizedDescription).font(.caption)
            }
        } else if let text { Text(text).font(.body).lineSpacing(2) }
    }

    private func albumFooter(_ row: MapEditablePostRecord, editing: Bool) -> some View {
        HStack(spacing: 4) {
            if !editing || store.selectedID == row.id { notebookBubble(row, editing: editing) }
            Spacer(minLength: 2)
            if row.id == store.selectedID && !isTyping { syncStatus(row) }
            if store.importingRecordIDs.contains(row.id) { ProgressView().controlSize(.small) }
        }.frame(minHeight: 44)
    }

    private func albumOpen(_ photo: MapEditablePostPhoto, row: MapEditablePostRecord) {
        guard !isCardLiftActive, liftedPhoto == nil, store.selectedID == row.id else { return }
        finishAlbumRemoval()
        guard let live = editableRow(row.id) else { return }
        photoSession = MapNotebookPhotoSession(record: live, opening: photo.id, includesVideo: true,
                                               editable: canEditContent(live))
    }

    private func albumGrid(_ row: MapEditablePostRecord, photos: [MapEditablePostPhoto], n: Int, side: CGFloat,
                           append: Bool, editing: Bool) -> some View {
        let rows = (n + (append ? 1 : 0) + 2) / 3
        let actions = PostAlbumDragActions(zone: albumZone, lift: { liftedPhoto = $0 },
                                           remove: { stageAlbumRemoval($0, from: row) })
        return ZStack(alignment: .topLeading) {
            PostGalleryDraftGrid(items: Binding(get: { photos.map(PostAlbumGridItem.notebook) }, set: { items in
                finishAlbumRemoval()
                let order = items.map(\.id)
                edit(row.id) { live in
                    guard order.count == live.photos.count, Set(order) == Set(live.photos.map(\.id)) else { return }
                    let lookup = Dictionary(uniqueKeysWithValues: live.photos.map { ($0.id, $0) })
                    live.photos = order.compactMap { lookup[$0] }
                }
            }), isPublished: !editing, tileSize: .init(width: side, height: side), columns: 3, gap: 3,
               visibleCount: photos.count, albumDrag: actions) { action in
                if case .viewPhoto(let id) = action, let photo = photos.first(where: { $0.id == id }) {
                    albumOpen(photo, row: row)
                }
            }
            .disabled(editing && store.importingRecordIDs.contains(row.id))
            if photos.count > n && n > 0 {
                Text("+\(photos.count - n)").font(.title2.bold()).foregroundStyle(.white)
                    .frame(width: side, height: side).background(.black.opacity(0.35))
                    .offset(x: CGFloat((n-1)%3)*(side+3), y: CGFloat((n-1)/3)*(side+3)).allowsHitTesting(false)
            }
            if editing && photos.count < 9 {
                Button { finishAlbumRemoval(); chooseMedia(recordID: row.id) } label: {
                    if append {
                        Rectangle().fill(palette.primary.opacity(0.055)).frame(width: side, height: side)
                            .overlay { Image(systemName: "plus").font(.title.weight(.light)).foregroundStyle(palette.secondary) }
                    } else {
                        Image(systemName: "photo.badge.plus").padding(7).background(.regularMaterial, in: Circle())
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }.buttonStyle(.plain).accessibilityLabel("Add photos or video")
                .accessibilityIdentifier("maptalk.editable-post.add-photos")
                .frame(width: side, height: side, alignment: .bottomTrailing)
                .offset(x: CGFloat((append ? n : max(0,n-1))%3)*(side+3), y: CGFloat((append ? n : max(0,n-1))/3)*(side+3))
            }
        }
        .frame(width: 3*side + 6, height: CGFloat(rows)*side + CGFloat(max(0,rows-1))*3, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func postcard(_ record: MapEditablePostRecord, canvas: CGSize) -> some View {
        Group {
            if let row = revision?.value, row.id == record.id {
                albumPage(row)
            } else if originalProvider != nil || (record.isPlacementOnly && readableLegacyIDs(record, editing: false) == nil) {
                originalPost(record, canvas: canvas)
            } else if store.previewsPublication,
                      let post = store.publicationSamplePost(for: record, author: PreviewData.currentUser) {
                originalPost(record, canvas: canvas, sample: post)
            } else {
                albumPage(record)
            }
        }
        .transformEnvironment(\.isScrollEnabled) { enabled in
            if revision?.value.id == record.id { enabled = true }
        }
        .opacity(isCardLiftActive && drag?.record?.id == record.id ? 0.4 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("maptalk.editable-post.card")
        .accessibilityAction(named: "Older Post at this place") {
            guard canPage else { return }
            store.selectNeighbor(in: visibleRecords, offset: 1)
        }
        .accessibilityAction(named: "Newer Post at this place") {
            guard canPage else { return }
            store.selectNeighbor(in: visibleRecords, offset: -1)
        }
    }

    /// The organizer may move this ID, but reading it is never an edit or a
    /// second publication. Media URLs can resolve later via the account cache.
    @ViewBuilder
    private func originalPost(_ record: MapEditablePostRecord, canvas: CGSize, sample: RealPost? = nil) -> some View {
        let original = originalProvider?(record.id)
        if let source = sample ?? original?.post ?? (originalProvider == nil ? store.publishedOrganizerPost(record.id, in: environment) : nil) {
            let saved = managesOriginals && environment.backend != nil && source.userId == environment.currentUser.id
                ? notebook.records.first { $0.id == record.id && !$0.isDraft && $0.audience == MapEditablePostAudience(source.visibility) } : nil
            let post = saved?.applyingContent(to: source, owner: source.userId) ?? source
            let locked = original?.isPrivate ?? (post.visibility == .privateOnly)
            let audience = managesOriginals ? MapEditablePostAudience(post.visibility)
                : (allowsContentEditing ? store.publicationAudience(for: record) : nil)
            Group {
                if sample != nil {
                    // The detached preview must never hydrate through a signed-in account.
                    let author = PreviewData.currentUser
                    ExperienceDetailView.postPreview(post, author: author, isExpanded: isExpanded,
                        onExpand: sheet.expand, onJourney: { _ in }, journeyProvider: { _ in nil },
                        userProvider: { $0 == author.id ? author : nil })
                        .appEnvironment(.detachedReaderPreview)
                        .environment(\.experienceLiveMediaHydrationEnabled, false)
                } else {
                    ExperienceDetailView.postPreview(post, author: userProvider(post.userId) ?? environment.currentUser,
                        isExpanded: isExpanded, onExpand: sheet.expand, onJourney: onOpenBubble,
                        journeyProvider: journeyProvider, userProvider: userProvider)
                }
            }
                .environment(\.classicOwnerPostReader, saved?.id)
                .transformEnvironment(\.friendStoryExpectedMedia) { slots in
                    if saved != nil { slots = [] }
                }
                .environment(\.allowsPostManagementMenu, originalProvider != nil && !managesOriginals && post.userId != environment.currentUser.id)
                .transformEnvironment(\.sharedPostPageSelected) { $0 = $0 && store.selectedID == record.id }
                .environment(\.postCompactViewportSize, canvas)
                .environment(\.postOwnerMenuGutter, audience == nil ? 0 : (managesOriginals && !locked ? 44 : audienceMenuGutter))
                .transformEnvironment(\.friendStoryPlaybackEnabled) { $0 = $0 && store.selectedID == record.id && !isCardLiftActive }
                .background(ExperiencePagerVerticalBounceGuard())
                .mapNotebookPublishedPickup(readerLift(for: record), organizing: drag?.isEditingMap == true)
                .overlay(alignment: .topTrailing) {
                    if let audience {
                        publicationMenu(record, audience: audience, overVideo: post.attachments.count == 1, locked: locked)
                            .padding(.trailing, 18)
                            .padding(.top, 5)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(sample == nil ? "maptalk.organizer.original.\(record.id)" : "maptalk.editable-post.published-reader")
        } else {
            // Do not make a synthetic private card from an absent original.
            ContentUnavailableView("Post unavailable", systemImage: "note.text",
                                   description: Text("Reconnect to load this Post."))
        }
    }

    @ViewBuilder
    private func placePostProgress(_ record: MapEditablePostRecord, pages: [MapEditablePostRecord]) -> some View {
        if pages.count > 1 {
            let id = swipePageIDs == nil ? record.id : (pagerID ?? record.id)
            let selected = pages.firstIndex { $0.id == id } ?? 0
            let ink = publishedVideoReachesBottom ? UIColor.white : UIColor(palette.primary)
            MapPostPageControl(count: pages.count, page: selected,
                activeColor: ink.withAlphaComponent(0.78), inactiveColor: ink.withAlphaComponent(0.23),
                accessibilityID: "maptalk.editable-post.page-control") { index, scrubbing in
                    guard !isCardLiftActive, pages.indices.contains(index) else { return }
                    let target = pages[index].id
                    swipePageIDs = nil
                    if pagerID != target {
                        withAnimation(reduceMotion || scrubbing ? nil : .smooth(duration: 0.23)) { pagerID = target }
                    }
                    // While tracking, only the card under the finger changes. Committing on release
                    // keeps crossed entries out of the editing, persistence and media hydration paths.
                    if !scrubbing, store.selectedID != target { store.select(target) }
                }
                .frame(maxWidth: 200)
                .frame(height: 44)
                .disabled(isCardLiftActive)
                .accessibilityIdentifier("maptalk.editable-post.page-control")
        }
    }

    private func publicationMenu(_ record: MapEditablePostRecord, audience: MapEditablePostAudience,
                                 overVideo: Bool = false, locked: Bool = false) -> some View {
        let demo = managesOriginals && environment.backend == nil
        let source = managesOriginals && !demo ? notebook.records.first { $0.id == record.id } : record
        let canDelete = managesOriginals || record.isPlacementOnly || store.canDeleteEntry(record.id)
        return MapPostPublicationMenu(audience: audience, overVideo: overVideo, locked: locked,
            canPublish: !managesOriginals && record.isDraft && audience == .privateOnly,
            supportsFriends: demo || (notebook.supportsFriendsPublication && source.map {
                $0.hasAttachedBubble != true || notebook.canShareOriginalBubble($0)
            } == true),
            edit: managesOriginals ? {
                guard let post = originalProvider?(record.id)?.post, store.selectedID == record.id else { return }
                var revision = source
                if demo {
                    revision = MapPostStore.layoutRecord(post, at: record.locationID, owner: environment.currentUser.id)
                    revision?.caption = post.inlineBubbleBody ?? post.albumBody ?? post.message ?? ""
                }
                guard let revision, revision.audience == audience else { publicationIssue = "Reopen this Post after syncing."; return }
                self.revision = Revision(original: revision, value: revision)
            } : nil,
            delete: canDelete ? {
                focusedField = nil
                confirmation = .delete(MapPostDeletionTarget(record))
            } : nil, isChanging: saving || notebook.changingPublicationID == record.id) { next in
                if next == .friends && audience == .privateOnly {
                    focusedField = nil
                    let bubbles = record.hasAttachedBubble == true || record.inlineBubbles?.isEmpty == false ||
                        originalProvider?(record.id)?.post.inlineBubbles?.isEmpty == false
                    confirmation = .share(record.id, hasBubbles: bubbles)
                } else {
                    applyAudience(next, id: record.id, current: audience)
                }
            }
            .disabled(isCardLiftActive || store.selectedID != record.id || saving ||
                      notebook.changingPublicationID != nil || notebook.importingRecordIDs.contains(record.id))
    }

    private func applyAudience(_ next: MapEditablePostAudience, id: UUID, current: MapEditablePostAudience) {
        guard let selected = store.selectedRecord, selected.id == id, !saving else { return }
        let live = managesOriginals ? originalProvider?(id).map { MapEditablePostAudience($0.post.visibility) }
            : store.publicationAudience(for: visibleAlbum(selected))
        guard live == current else { return }
        finishAlbumRemoval()
        performAction(id) {
            if managesOriginals {
                try await notebook.changeVisibility(id, from: current, to: next, in: environment)
            } else {
                try await notebook.publish(id, to: next, in: environment)
                CityResolver.shared.resolve(selected.coordinate)
                if store.selectedID == id {
                    onPublished(selected)
                    onClose()
                }
            }
        }
    }

    private func performAction(_ id: UUID, action: @escaping @MainActor () async throws -> Void) {
        guard store.selectedID == id, !saving else { return }
        focusedField = nil
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do { try await action() }
            catch is CancellationError { }
            catch { if store.selectedID == id { publicationIssue = error.localizedDescription } }
        }
    }

    private func endEditing() {
        if let revision {
            focusedField = nil
            albumRemoval = nil
            store.cancelRevisionImport(revision.value.id)
        }
        revision = nil
        confirmation = nil
    }

    private func saveRevision() {
        finishAlbumRemoval()
        guard managesOriginals, let revision,
              !store.importingRecordIDs.contains(revision.value.id) else { return }
        let row = revision.value, baseline = revision.original
        if !revision.hasChanges { endEditing(); return }
        performAction(row.id) {
            try await notebook.saveRevision(row, original: baseline, in: environment)
            if self.revision?.value.id == row.id { endEditing() }
        }
    }

    private func readerLift(for record: MapEditablePostRecord) -> MapEditablePostCardLiftGesture {
        .reader(record.id, drag: drag, enabled: canLift(record)) { focusedField = nil }
    }

    private func notebookTitleField(_ record: MapEditablePostRecord) -> some View {
        let useTitle = notebook.supportsEntryTitle
        return TextField("Title", text: Binding(get: {
            guard let row = editableRow(record.id) else { return "" }
            return useTitle ? row.title ?? "" : row.placeName
        }, set: { value in
            edit(record.id) { row in
                if useTitle { row.title = value.isEmpty ? nil : value }
                else { row.placeName = value }
            }
        }))
        .font(.title3.weight(.semibold))
        .foregroundStyle(palette.primary)
        .focused($focusedField, equals: .title(record.id))
        .submitLabel(.next)
        .onSubmit { focusedField = .caption(record.id) }
        .accessibilityLabel("Title")
        .accessibilityIdentifier(useTitle ? "maptalk.editable-post.title" : "maptalk.editable-post.place")
    }

    private func captionField(_ record: MapEditablePostRecord) -> some View {
        let document = inlineDocument(record.id)
        return TextField("", text: Binding(
            get: { document.wrappedValue.plainCaption },
            set: { document.wrappedValue = document.wrappedValue.replacingPlainCaption($0) }
        ), prompt: Text("Write something…").foregroundColor(palette.editorHint), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.body)
            .foregroundStyle(palette.primary)
            .lineSpacing(2)
            .lineLimit(nil)
            .focused($focusedField, equals: .caption(record.id))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .accessibilityLabel("Post caption")
            .accessibilityIdentifier("maptalk.editable-post.caption")
    }

    private func inlineDocument(_ id: UUID) -> Binding<MapInlineMemoryDocument> {
        Binding(get: {
            guard let record = editableRow(id) else { return .init() }
            return .init(caption: record.caption, inlineBubbles: record.inlineBubbles ?? [])
        }, set: { document in
            edit(id) { record in
                record.caption = document.plainCaption
                let groups = document.inlineBubbles
                // Older clients and plain drafts omit this field; an explicit
                // empty array is reserved for removing the final saved group.
                if !groups.isEmpty || record.inlineBubbles != nil { record.inlineBubbles = groups }
            }
        })
    }

    private func readableLegacyIDs(_ record: MapEditablePostRecord, editing: Bool) -> [UUID]? {
        guard record.audience == .privateOnly || editing, record.hasAttachedBubble == true || record.legacyBubbleMemberIDs != nil,
              let backend = environment.backend, let original = backend.ownedMemories[record.id],
              original.ownerId == environment.currentUser.id,
              let frozen = backend.readableOwnerLegacyMemberIDs(in: original) else { return nil }
        return editing ? record.legacyBubbleMemberIDs : (record.legacyBubbleMemberIDs ?? frozen)
    }

    @ViewBuilder private func notebookBubble(_ record: MapEditablePostRecord, editing: Bool) -> some View {
        if record.hasAttachedBubble == true || record.legacyBubbleMemberIDs != nil {
            if let ids = readableLegacyIDs(record, editing: editing), editing || !ids.isEmpty,
               let backend = environment.backend, let parent = backend.ownedMemories[record.id],
               parent.visibility == record.audience.rawValue, let cluster = parent.cluster, cluster.id == record.id {
                MapOriginalBubbleControl(parentID: record.id, parentTitle: record.notebookDisplayTitle,
                    cluster: cluster, ids: ids, editing: editing, backend: backend, coordinate: record.coordinate) { updated in
                    guard editableRow(record.id)?.legacyBubbleMemberIDs == ids else { return }
                    edit(record.id) { $0.legacyBubbleMemberIDs = updated }
                }
            }
        } else if editing ? notebook.supportsInlinePostBubbles : record.inlineBubbles?.isEmpty == false {
            MapPostAuthorBubbleControl(parentID: record.id, parentTitle: record.notebookDisplayTitle,
                document: inlineDocument(record.id), editing: editing, dark: palette.colorScheme == .dark,
                coordinate: record.coordinate, onOpen: { focusedField = nil })
        }
    }

    private func chooseMedia(recordID: UUID, replacing id: UUID? = nil) {
        guard store.selectedID == recordID, !store.importingRecordIDs.contains(recordID),
              let record = editableRow(recordID),
              canEditContent(record),
              id != nil || record.photos.count < 9 else { return }
        focusedField = nil
        if store.previewsPublication {
            // The sample never touches the user's Photos library or writes a media file.
            guard let clip = MapPostStore.sampleVideo, let video = clip.videoURL else { return }
            edit(recordID) { draft in
                let sample = MapEditablePostPhoto(url: video, videoURL: video)
                if let id, let index = draft.photos.firstIndex(where: { $0.id == id }) {
                    draft.photos[index] = sample
                } else if id == nil, draft.photos.count < 9 {
                    draft.photos.append(sample)
                }
            }
            return
        }
        pickerItems = []
        pickerRecordID = record.id
        replacingMediaID = id
        showsPhotoPicker = true
    }

    private func editableRow(_ id: UUID) -> MapEditablePostRecord? {
        if let row = revision?.value, row.id == id { return row }
        return store.records.first { $0.id == id }
    }

    private func edit(_ id: UUID, _ change: (inout MapEditablePostRecord) -> Void) {
        guard store.selectedID == id, var row = editableRow(id), canEditContent(row) else { return }
        change(&row)
        write(row)
    }

    private func write(_ row: MapEditablePostRecord) {
        if revision?.value.id == row.id { revision?.value = row } else { store.update(row) }
    }

    private func importMedia(_ items: [PhotosPickerItem]) {
        guard let recordID = pickerRecordID, let record = editableRow(recordID),
              canEditContent(record),
              !store.importingRecordIDs.contains(recordID) else { return }
        // The record owns the transfer, not the temporary expanded/collapsed
        // view. Closing this sheet must not cancel an accepted selection.
        store.importMedia(items, recordID: recordID, replacingID: replacingMediaID,
                          revision: revision == nil ? nil : Binding(get: { revision?.value }, set: { row in
                              if let row, revision?.value.id == row.id { revision?.value = row }
                          }),
                          retainingIn: environment.mapPostNotebook.productionMediaDirectory)
        pickerItems = []
    }

    private func synchronizeEditingState() {
        focusedField = nil
        guard !allowsContentEditing else { return }
        // Already accepted media transfers remain owned by the store.
        showsPhotoPicker = false
        pickerItems = []
        pickerRecordID = nil
        replacingMediaID = nil
    }

}

/// The same author picker as an inline Bubble, but the existing snapshot is
/// the seed. Nothing is created, re-anchored in the caption, or republished.
struct MapOriginalBubbleControl: View {
    let parentID: UUID
    let parentTitle: String?
    let cluster: BackendCluster
    let ids: [UUID]
    let editing: Bool
    let backend: BackendStore
    var coordinate: CLLocationCoordinate2D?
    let save: ([UUID]) -> Void
    @Environment(\.appEnv) private var env
    @Environment(\.postCardPalette) private var palette
    @State private var replay: OwnerPostBubbleSelection?

    private func catalog() -> [MapPostInlineMember] {
        guard backend.isActive, env.myMapArchive.currentUserID == backend.user.id else { return [] }
        let saved = backend.ownerLegacyBubbleItems(parentID: parentID)
        let existing = Set(cluster.members.map(\.id))
        let new = MapPostInlineMember.ownItems(snapshot: env.myMapArchive.privateSnapshots.value, owner: backend.user.id,
            excluding: parentID, confirmed: backend.ownInlineBubbleMemberIDs.subtracting(existing))
        return saved + new
    }

    var body: some View {
        Button {
            replay = .init(parentID: parentID, parentTitle: parentTitle, owner: backend.user.id, ids: ids,
                source: .original(frozenIDs: Set(cluster.members.map(\.id))))
        } label: {
            let markers = ids.map { id in
                let category = cluster.members.first { $0.id == id }?.place?.category
                    ?? backend.ownedMemories[id]?.place?.category
                return (id: id, category: category.flatMap(POICategory.init(rawValue:)) ?? .other)
            }
            Group {
                if !markers.isEmpty {
                    MapPostInlineMarkerStack(markers: markers, dark: palette.colorScheme == .dark)
                } else {
                    Label("Check-ins", systemImage: "plus").font(.subheadline).foregroundStyle(palette.editorHint)
                }
            }
            .foregroundStyle(palette.primary)
            // The compact map sheet scales its content slightly; keep the
            // on-screen target at least 44 pt without enlarging the artwork.
            .frame(minWidth: 46, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ids.isEmpty ? "Add check-ins" : "Open original Bubble")
        .accessibilityValue("\(ids.count) memories")
        .accessibilityIdentifier("maptalk.editable-post.original-bubble")
        .postMapRemoval(editing && !ids.isEmpty ? { save([]) } : nil)
        .fullScreenCover(item: $replay) { page in
            OwnerPostBubbleReplay(selection: page, parentIsCurrent: { ids == page.ids },
                authorImport: editing ? coordinate.map { anchor in
                    .init(coordinate: anchor, budget: 50, catalog: catalog,
                          isCurrent: { editing && backend.user.id == page.owner && ids == $0 },
                          save: { _, members in save(members) })
                } : nil)
        }
    }
}

/// The same controls for the same Post. Only a draft has a primary Publish action.
private struct MapPostPublicationMenu: View {
    let audience: MapEditablePostAudience
    let overVideo: Bool
    let locked: Bool
    let canPublish: Bool
    let supportsFriends: Bool
    let edit: (() -> Void)?
    let delete: (() -> Void)?
    let isChanging: Bool
    let select: (MapEditablePostAudience) -> Void
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            if edit != nil && locked { PostPrivateLock() }
            if isChanging {
                ProgressView().controlSize(.small)
            } else {
                if edit != nil || delete != nil {
                    Menu {
                        if let edit { Button("Edit", systemImage: "pencil", action: edit) }
                        if !canPublish {
                            Menu("Visibility", systemImage: audience.icon) { choices }
                        }
                        if let delete {
                            Divider()
                            Button("Delete", systemImage: "trash", role: .destructive, action: delete)
                                .accessibilityIdentifier("maptalk.editable-post.delete-entry")
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.body.weight(.semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Post options")
                    .menuOrder(.fixed)
                }
                if canPublish {
                    Menu { choices } label: {
                        Text("Publish").font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("maptalk.editable-post.publication")
                    .menuOrder(.fixed)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(overVideo ? Color.white : palette.primary)
        .background {
            if overVideo { Capsule().fill(.black.opacity(0.42)).padding(.vertical, 6) }
        }
        .frame(minWidth: 44, minHeight: 44)
    }

    @ViewBuilder private var choices: some View {
        ForEach([MapEditablePostAudience.friends, .privateOnly]) { choice in
            let current = !canPublish && audience == choice
            Button(choice.title, systemImage: current ? "checkmark" : choice.icon) { select(choice) }
                .disabled(current || (choice == .friends && !supportsFriends))
        }
    }
}

struct MapPostNotebookImage: View {
    let photo: MapEditablePostPhoto
    let size: CGSize
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        MapImage(url: photo.posterURL, thumbnailSize: size) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    palette.primary.opacity(0.045)
                    Image(systemName: "photo")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(palette.secondary.opacity(0.4))
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay {
            if photo.isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 3)
                    .allowsHitTesting(false)
            }
        }
    }
}

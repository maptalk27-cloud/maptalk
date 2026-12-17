import SwiftUI
import Combine
import AVKit
import PhotosUI

/// An editable local postcard on the existing home map, never another page.
struct MapEditablePostCard: View {
    @ObservedObject var store: MapEditablePostPreviewStore
    let isExpanded: Bool
    let drag: MapEditablePostPinDrag?
    /// Map organizers show the whole place; a list selection keeps its audience scope.
    let includesOriginalPosts: Bool
    /// A display layout references finished originals, never editable copies or a blank page.
    let orderedPosts: [MapEditablePostRecord]?
    let originalProvider: ((UUID) -> RealPost?)?
    let managesOriginals: Bool
    let profileStartingPost: RealPost?
    let journeyProvider: (UUID) -> JourneyPost?
    let userProvider: (UUID) -> User?
    let onOpenBubble: (JourneyPost) -> Void
    let onExpand: () -> Void
    let onClose: () -> Void

    @AppStorage(PostCardPalette.storageKey) private var palette: PostCardPalette = .white
    @Environment(\.appEnv) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var audienceMenuGutter: CGFloat = 78
    @FocusState private var focusedField: Field?
    // The inline body is a UIKit first responder, not a SwiftUI TextField.
    // In particular, leaving Title must not clear the newly focused body.
    @State private var inlineCaptionFocus: UUID?
    @State private var showsPhotoPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var pickerRecordID: UUID?
    @State private var replacingMediaID: UUID?
    @State private var compactCanvas: CGSize?
    @State private var pagerID: UUID?
    /// Only used to commit a completed horizontal swipe. Never disable the
    /// visible card just because a scroll view reported a transient phase.
    @State private var swipePageIDs: [UUID]?
    @State private var editingRecordID: UUID?
    @State private var requestedFocus: Field?
    @State private var showsSyncIssue = false
    @State private var publicationIssue: String?
    @State private var pendingEdit: MapEditablePostRecord?
    @State private var editBaseline: MapEditablePostRecord?
    @State private var keyboardVisible = false
    @State private var confirmation: MapPostConfirmation?
    private var sheetDetent: Binding<PresentationDetent>?
    @State private var saving = false
#if DEBUG && targetEnvironment(simulator)
    @State private var selectedVideo: UUID?
    @State private var videoRequest = UUID()
    @State private var mediaIssue: String?
#endif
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
    // Keep the same page in the private profile pager when its role changes
    // to an original. Do not import all its already-published siblings.
    @State private var publishedHere: Set<UUID> = []

    init(store: MapEditablePostPreviewStore, isExpanded: Bool, drag: MapEditablePostPinDrag? = nil,
         includesOriginalPosts: Bool = false, profileStartingPost: RealPost? = nil,
         originalProvider: ((UUID) -> RealPost?)? = nil, orderedPosts: [MapEditablePostRecord]? = nil,
         managesOriginals: Bool = false,
         journeyProvider: @escaping (UUID) -> JourneyPost? = { _ in nil },
         userProvider: @escaping (UUID) -> User? = { _ in nil },
         onOpenBubble: @escaping (JourneyPost) -> Void = { _ in },
         onExpand: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.store = store
        self.isExpanded = isExpanded
        self.drag = drag
        self.includesOriginalPosts = includesOriginalPosts
        self.originalProvider = originalProvider
        self.managesOriginals = managesOriginals
        self.orderedPosts = orderedPosts
        self.profileStartingPost = profileStartingPost
        self.journeyProvider = journeyProvider
        self.userProvider = userProvider
        self.onOpenBubble = onOpenBubble
        self.onExpand = onExpand
        self.onClose = onClose
        _pagerID = State(initialValue: profileStartingPost?.id ?? store.selectedID)
    }

    private enum Field: Hashable { case place(UUID), title(UUID), caption(UUID) }
    private var isTyping: Bool { focusedField != nil || inlineCaptionFocus != nil }

    private func usesInlineEditor(_ record: MapEditablePostRecord) -> Bool {
        return record.hasAttachedBubble != true && (store.supportsInlinePostBubbles || record.inlineBubbles?.isEmpty == false)
    }

    private func setEditorFocus(_ field: Field?) {
        if case let .caption(id) = field, let record = editableRow(id),
           record.id == id, usesInlineEditor(record) {
            focusedField = nil
            inlineCaptionFocus = id
        } else {
            inlineCaptionFocus = nil
            focusedField = field
        }
    }
    private var publishedVideoReachesBottom: Bool {
        // A list swipe can reveal a cover before the selection changes.
        // Keep a single canvas through the swipe; the footer respects the safe inset.
        if orderedPosts != nil { return true }
        guard let record = store.selectedRecord, record.photos.count == 1
        else { return false }
        return originalProvider != nil || record.isPlacementOnly || (store.publicationAudience(for: record) ?? .privateOnly) != .privateOnly
    }
    func inMapSheet(detent: Binding<PresentationDetent>) -> some View {
        var card = self
        card.sheetDetent = detent
        return card
    }

    private var isCardLiftActive: Bool { drag?.isCardLift == true }
    private var allowsContentEditing: Bool { originalProvider == nil && drag?.isEditingMap != true }
    private var visibleRecords: [MapEditablePostRecord] {
        if let orderedPosts { return orderedPosts }
        let siblings = store.supportsNotebookEditing
            ? store.notebookPagerRecords(allowsAdding: allowsContentEditing)
            : store.recordsAtSelectedPlace.filter { allowsContentEditing || !store.isTransientDraft($0.id) }
        return MapNotebookReaderScope.pages(siblings, all: includesOriginalPosts, starting: profileStartingPost,
                                            selectedID: store.selectedID, retained: publishedHere)
    }
    private func canEditContent(_ record: MapEditablePostRecord) -> Bool {
        if pendingEdit?.id == record.id {
            return environment.backend == nil || (record.audience == .privateOnly && !record.isPlacementOnly)
        }
        return allowsContentEditing && !record.isPlacementOnly && record.audience == .privateOnly
            && (record.hasAttachedBubble != true || store.canShareOriginalBubble(record))
            && (store.publicationAudience(for: record) ?? .privateOnly) == .privateOnly
    }
    private func showsComposer(_ record: MapEditablePostRecord) -> Bool {
        canEditContent(record) && store.showsComposerLayout(for: record, editingRecordID: editingRecordID)
    }

    private func canLift(_ record: MapEditablePostRecord) -> Bool {
        pendingEdit == nil && drag != nil && !isExpanded && store.selectedID == record.id && !store.isTransientDraft(record.id)
    }

    private var cardSurface: some View {
        let pages = visibleRecords
        return GeometryReader { safe in
            if store.selectedRecord != nil {
                GeometryReader { geometry in
                    postPager(pages, canvas: compactCanvas ?? geometry.size, viewport: geometry.size)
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
        .environment(\.colorScheme, palette.colorScheme)
        .environment(\.postCardPalette, palette)
        .onChange(of: focusedField) { _, field in
            guard !isExpanded, let row = store.selectedRecord, usesAlbumNotebook(row),
                  field == .title(row.id) || field == .place(row.id) else { return }
            onExpand()
        }
        .task { await store.preparePublicationActionsIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
        }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded, pendingEdit != nil { setEditorFocus(nil) }
        }
        // Never present over a dismissing keyboard. A compact sheet without a
        // keyboard can confirm immediately; re-expanding cancels the request.
        .task(id: isExpanded || keyboardVisible ? nil : pendingEdit?.id) {
            guard !isExpanded, !keyboardVisible, pendingEdit != nil, confirmation == nil else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            requestEndEditing()
        }
        .onChange(of: store.selectedRecord?.id, initial: true) { _, _ in
            endEditing()
            finishAlbumRemoval()
            liftedPhoto = nil
#if DEBUG && targetEnvironment(simulator)
            selectedVideo = nil
            videoRequest = UUID()
#endif
            photoSession = nil
            synchronizeEditingState()
        }
        .onChange(of: allowsContentEditing) { _, _ in
            synchronizeEditingState()
        }
        .onChange(of: store.selectedRecord?.locationID, initial: true) { _, locationID in
            if allowsContentEditing, locationID != nil { prepareLeadingPage() }
        }
        .onChange(of: store.importingRecordIDs) { previous, current in
            // An import belongs to the record and can finish after a page turn. Keep
            // the next blank page available without interrupting text entry.
            if allowsContentEditing, editingRecordID == nil,
               !previous.subtracting(current).isEmpty {
                prepareLeadingPage()
            }
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickerItems,
                      maxSelectionCount: replacingMediaID == nil ? max(1, 9 - ((pendingEdit ?? store.selectedRecord)?.photos.count ?? 0)) : 1,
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
            if store.hasSyncConflict {
                Button("Resolve sync conflict") { store.resolveSyncConflictKeepingCopies() }
            } else {
                Button("Retry") { store.retrySync() }
            }
            Button("Close", role: .cancel) { }
        } message: {
            Text((store.selectedRecord.flatMap { store.syncIssue(for: $0.id) } ?? "Your changes are still on this phone.")
                 + (store.hasSyncConflict
                    ? " Resolving uses the server’s placement for original Posts. Conflicting private edits are kept as separate private copies." : ""))
        }
        .alert("Couldn't update this Post", isPresented: Binding(
            get: { publicationIssue != nil }, set: { if !$0 { publicationIssue = nil } }
        )) {
            Button("OK", role: .cancel) { publicationIssue = nil }
        } message: {
            Text(publicationIssue ?? "Please try again.")
        }
#if DEBUG && targetEnvironment(simulator)
        .alert("Video unavailable", isPresented: Binding(get: { mediaIssue != nil },
                 set: { if !$0 { mediaIssue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(mediaIssue ?? "Reconnect and tap the video to retry.") }
#endif
    }

    var body: some View {
        if let sheetDetent {
            cardBody.background {
                if let drag { MapEditablePostSheetFrameReader { drag.sheetFrame = $0 } }
            }
            .mapNotebookSheet(detent: sheetDetent, isLifting: isCardLiftActive, isEditing: pendingEdit != nil || confirmation != nil)
        } else {
            cardBody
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
            MapNotebookPhotoViewer(session: session, store: store, replace: { media in
                viewerReplacement = (session.id, media); photoSession = nil
            }, remove: { media in
                guard let row = editableRow(session.id), store.selectedID == session.id else { return }
                stageAlbumRemoval(media, from: row); photoSession = nil
            })
        }
        .modifier(MapPostPrompt(target: $confirmation, keepEditing: onExpand) { action in
            switch action {
            case .discard: endEditing()
            case .share(let id, _): applyAudience(.friends, id: id, current: .privateOnly)
            case .delete(let entry): try await deleteOriginal(entry.id)
            }
        })
    }

    private func deleteOriginal(_ id: UUID) async throws {
        guard let selected = store.selectedRecord, selected.id == id,
              managesOriginals || allowsContentEditing else { throw CancellationError() }
        let notebook = managesOriginals ? environment.mapPostNotebook : store
        var target = selected
        if managesOriginals {
            guard let original = originalProvider?(id) else { throw CancellationError() }
            target.audience = MapEditablePostAudience(original.visibility)
        }
        try await notebook.deleteMapOriginal(target, owner: environment.currentUser.id)
        if managesOriginals { close(); return }
        if editingRecordID == id {
            setEditorFocus(nil)
            editingRecordID = nil
        }
        if store.selectedID == nil { close() }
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
                        .transformEnvironment(\.isScrollEnabled) { enabled in
                            if pendingEdit?.id == record.id { enabled = true }
                        }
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
        .scrollDisabled(isCardLiftActive || pendingEdit != nil || saving)
    }

    private func updateSwipe(_ phase: ScrollPhase, geometry: ScrollGeometry, ids: [UUID], proxy: ScrollViewProxy) {
        switch phase {
        case .interacting:
            swipePageIDs = ids
        case .idle:
            guard let initialIDs = swipePageIDs else { return }
            swipePageIDs = nil
            // Import may have inserted a leading page while scrolling. Don't use an old index.
            guard initialIDs == ids else { anchorSelectedPage(in: ids, using: proxy); return }
            let width = geometry.containerSize.width
            guard !isCardLiftActive, width > 0, !ids.isEmpty else { return }
            let offset = (geometry.contentOffset.x + geometry.contentInsets.leading) / width
            let id = ids[min(ids.count - 1, max(0, Int(offset.rounded())))]
            if id != store.selectedID { store.select(id) }
        default: break
        }
    }

    @ViewBuilder
    private func notebookFooter(_ pages: [MapEditablePostRecord]) -> some View {
            if pendingEdit == nil, !isTyping, !isCardLiftActive, liftedPhoto == nil, albumRemoval == nil, let record = store.selectedRecord {
                VStack(spacing: 3) {
                    if !usesAlbumNotebook(record) { syncStatus(record) }
                    if orderedPosts == nil, pages.count > 1 {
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
        if store.hasUnconfirmedChanges(row) {
            if store.syncIssue(for: row.id) != nil {
                Button { showsSyncIssue = true } label: {
                    Label("Not synced", systemImage: "icloud.slash")
                        .font(.caption2).lineLimit(1).foregroundStyle(palette.secondary)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(palette.background, in: Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("maptalk.editable-post.sync-issue")
            } else {
                Text(store.isSyncing(row.id) ? "Syncing…" : "Waiting to sync")
                    .font(.caption2).lineLimit(1).foregroundStyle(palette.secondary)
                    .accessibilityIdentifier("maptalk.editable-post.sync-status")
            }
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
#if DEBUG && targetEnvironment(simulator)
        if environment.backend == nil && !MapNotebookMergePreview.classicLayout { return false }
#endif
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
    private func finishAlbumRemoval() {
        guard let pending = albumRemoval else { return }
        albumRemoval = nil
        guard environment.currentUser.id == pending.owner, var row = editableRow(pending.record),
              canEditContent(row),
              let i = row.photos.firstIndex(where: { $0.id == pending.photo.id ||
                  (pending.photo.url.isFileURL && $0.url == pending.photo.url) }) else { return }
        row.photos.remove(at: i)
        if pendingEdit?.id == row.id { pendingEdit = row } else { store.update(row) }
    }

    private func albumPage(_ row: MapEditablePostRecord) -> some View {
        let editing = canEditContent(row)
        let photos = row.photos.filter { photo in
            guard let pending = albumRemoval, pending.record == row.id else { return true }
            return photo.id != pending.photo.id && !(pending.photo.url.isFileURL && photo.url == pending.photo.url)
        }
        let caption = PostCaption.visibleText(row.caption)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if editing {
                    if store.supportsEntryTitle { notebookTitleField(row, albumStyle: true) } else { placeField(row, albumStyle: true) }
                } else { Text(row.title ?? row.placeName).font(.title3.weight(.semibold)).lineLimit(1) }
                Spacer(minLength: 0)
                if pendingEdit?.id == row.id {
                    Button(action: saveRevision) {
                        Image(systemName: "checkmark").font(.body.weight(.semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(palette.primary)
                    .accessibilityLabel("Save changes")
                    .disabled(store.importingRecordIDs.contains(row.id))
                } else if allowsContentEditing, let audience = store.publicationAudience(for: row) {
                    publicationMenu(row, audience: audience)
                } else if editing {
                    Text("Publish ↗").font(.subheadline).foregroundStyle(palette.secondary).opacity(0.5)
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .frame(minHeight: 44).padding(.horizontal, 16).padding(.top, 8)
            .gesture(readerLift(for: row))
            PostAlbumNotebookContent(count: photos.count, editing: editing, expanded: isExpanded, text: caption ?? "") {
                albumCaption(row, text: caption, editing: editing || pendingEdit?.id == row.id)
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
        if editing && isExpanded && (inlineCaptionFocus == row.id || focusedField == .caption(row.id)) {
            captionField(row, albumStyle: true)
            if let issue = PrivatePostTextIssue.issue(in: row) { Text(issue.localizedDescription).font(.caption) }
        } else if editing {
            Button {
                if !isExpanded { onExpand() }
                setEditorFocus(.caption(row.id))
            } label: {
                Text(text ?? "Write something…").font(.body).lineSpacing(2)
                    .foregroundStyle(text == nil ? palette.editorHint : palette.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).multilineTextAlignment(.leading)
            .accessibilityIdentifier("maptalk.editable-post.read-caption")
        } else if let text { Text(text).font(.body).lineSpacing(2) }
    }

    private func albumFooter(_ row: MapEditablePostRecord, editing: Bool) -> some View {
        HStack(spacing: 4) {
            if showsNotebookBubble(row, editing: editing) {
                notebookBubble(row, editing: editing)
            }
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
            if let pendingEdit, pendingEdit.id == record.id {
                albumPage(pendingEdit)
                    .task(id: isExpanded) {
                        guard isExpanded, confirmation == nil else { return }
                        await Task.yield()
                        if !Task.isCancelled && !isTyping { setEditorFocus(.caption(record.id)) }
                    }
            } else if originalProvider != nil || (record.isPlacementOnly && readableLegacyIDs(record, editing: false) == nil) {
                originalPost(record, canvas: canvas)
            }
            else if store.previewsPublication,
                    let post = store.publicationSamplePost(for: record, author: PreviewData.currentUser) {
                originalPost(record, canvas: canvas, sample: post)
            }
            else {
#if DEBUG && targetEnvironment(simulator)
                if environment.backend == nil && !MapNotebookMergePreview.classicLayout {
                    // Preserve the original comparison fixture, never a real account route.
                    privateNotebookPage(record, canvas: canvas)
                } else {
                    albumPage(record)
                }
#else
                albumPage(record)
#endif
            }
        }
        .background(palette.background.ignoresSafeArea())
        .opacity(isCardLiftActive && drag?.record?.id == record.id ? 0.4 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("maptalk.editable-post.card")
        .accessibilityAction(.escape, close)
        .accessibilityAction(named: "Older Post at this place") {
            guard !isCardLiftActive, pendingEdit == nil, !saving else { return }
            store.selectNeighbor(in: visibleRecords, offset: 1)
        }
        .accessibilityAction(named: Text(canEditContent(record) ? "Newer Post or add at this place" : "Newer Post at this place")) {
            guard !isCardLiftActive, pendingEdit == nil, !saving else { return }
            if allowsContentEditing { prepareLeadingPage() }
            store.selectNeighbor(in: visibleRecords, offset: -1)
        }
    }

#if DEBUG && targetEnvironment(simulator)
    private func privateNotebookPage(_ record: MapEditablePostRecord, canvas: CGSize) -> some View {
        let hasPhotos = !record.photos.isEmpty
        let isImporting = store.importingRecordIDs.contains(record.id)
        let composing = showsComposer(record)
        let readingTitle = PostCaption.visibleText(record.title)
            ?? (!store.supportsNotebookEditing ? PostCaption.visibleText(record.placeName) : nil)
        let caption = PostCaption.visibleText(record.caption)
        // Some older entries already stored their title as the first line of the body.
        let readingBody = readingTitle != nil && readingTitle == RealPost.titleLine(in: caption)
            ? caption.flatMap { PostCaption.visibleText(String($0.drop(while: { !$0.isNewline }))) }
            : caption
        let scrollsContent = isExpanded || (composing && isTyping)
        let editorBubble = composing && showsNotebookBubble(record, editing: true)
        // Same geometry as the reader: the capsule is above the footer, not
        // on top of a photo, Delete, or the pager's touchable center dots.
        let bubbleBottom = PostReadingStyle.bottomInset + (isTyping ? 0 : 48)
        return ScrollViewReader { scroll in
            MapNotebookVerticalScroll(allowsScrolling: scrollsContent) {
                Group {
                    if composing {
                        VStack(alignment: .leading, spacing: 12) {
                            header(record, composing: true)
                                .zIndex(1)
                            captionField(record)
                            if environment.backend != nil, let issue = PrivatePostTextIssue.issue(in: record) {
                                Text(issue.localizedDescription)
                                    .font(.footnote).foregroundStyle(palette.secondary)
                            }
                            editingPhotos(record)
                            if isImporting { ProgressView().frame(maxWidth: .infinity) }
                            if store.showsDeleteInEditor(for: record) {
                                Button(role: .destructive) {
                                    setEditorFocus(nil)
                                    confirmation = .delete(MapPostDeletionTarget(record))
                                } label: {
                                    Label("Delete Post", systemImage: "trash")
                                        .font(.footnote)
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .disabled(isImporting)
                                .accessibilityIdentifier("maptalk.editable-post.delete-entry")
                            }
                        }
                        .disabled(store.changingPublicationID == record.id)
                        .onAppear {
                            if let requestedFocus, store.selectedID == record.id {
                                setEditorFocus(requestedFocus)
                                self.requestedFocus = nil
                            }
                        }
                    } else {
                        MapPostReadingColumn(author: environment.currentUser, createdAt: record.createdAt,
                                             pictures: record.photos, playingVideo: record.id == store.selectedID ? selectedVideo : nil,
                                             hasCaption: readingTitle != nil || readingBody != nil,
                                             hasBubble: showsNotebookBubble(record, editing: false),
                                             isExpanded: isExpanded, canvas: canvas,
                                             onMediaTap: { photo in openMedia(photo, in: record) },
                                             onRevealAll: onExpand,
                                             stopVideo: { selectedVideo = nil }) {
                            header(record, composing: false)
                        } caption: {
                            VStack(alignment: .leading, spacing: 2) {
                                if let readingTitle {
                                    notebookReadingTitle(record, title: readingTitle)
                                }
                                if let readingBody {
                                    readingCaption(record, body: readingBody, hasPhotos: hasPhotos)
                                }
                            }
                        } bubble: {
                            notebookBubble(record, editing: false)
                        }
                        .overlay(alignment: .topTrailing) {
                            postOwnerActions(record, composing: false)
                                .offset(y: -11)
                        }
                    }
                }
                .frame(width: max(0, canvas.width - 2 * PostReadingStyle.sideInset), alignment: .topLeading)
                .padding(.horizontal, PostReadingStyle.sideInset)
                .padding(.top, PostReadingStyle.topInset)
                .padding(.bottom, composing && !editorBubble ? 44 : PostReadingStyle.bottomInset)
                .frame(minHeight: max(0, canvas.height - (editorBubble ? 44 + bubbleBottom : 0)), alignment: .top)
                .id("editable-post-top")
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
                if editorBubble {
                    notebookBubble(record, editing: true)
                        .frame(minHeight: 44, alignment: .trailing)
                        .padding(.horizontal, PostReadingStyle.sideInset)
                        .padding(.bottom, bubbleBottom)
                        .disabled(store.changingPublicationID != nil || isCardLiftActive)
                }
            }
            .onChange(of: scrollsContent) { _, scrolls in
                // A compact reader already fits. Don't issue a second scroll while the sheet settles.
                guard !scrolls, composing else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { scroll.scrollTo("editable-post-top", anchor: .top) }
            }
            .onChange(of: composing) { _, _ in
                scroll.scrollTo("editable-post-top", anchor: .top)
            }
        }
    }

#endif
    /// The organizer may move this ID, but reading it is never an edit or a
    /// second publication. Media URLs can resolve later via the account cache.
    @ViewBuilder
    private func originalPost(_ record: MapEditablePostRecord, canvas: CGSize, sample: RealPost? = nil) -> some View {
        let resolve = originalProvider ?? { store.publishedOrganizerPost($0, in: environment) }
        if let post = sample ?? resolve(record.id) {
            let audience = managesOriginals ? MapEditablePostAudience(post.visibility)
                : (allowsContentEditing ? store.publicationAudience(for: record) : nil)
            Group {
                if sample != nil {
                    // The detached preview must never hydrate through a signed-in account.
                    let author = PreviewData.currentUser
                    ExperienceDetailView.postPreview(post, author: author, isExpanded: isExpanded,
                        onExpand: onExpand, onJourney: { _ in }, journeyProvider: { _ in nil },
                        userProvider: { $0 == author.id ? author : nil })
                        .appEnvironment(.detachedReaderPreview)
                        .environment(\.experienceLiveMediaHydrationEnabled, false)
                } else {
                    ExperienceDetailView.postPreview(post, author: userProvider(post.userId) ?? environment.currentUser,
                        isExpanded: isExpanded, onExpand: onExpand, onJourney: onOpenBubble,
                        journeyProvider: journeyProvider, userProvider: userProvider)
                        .environment(\.friendStoryExpectedMedia, record.photos.map {
                            FriendStoryMediaDescriptor(id: $0.id, kind: $0.isVideo ? .video : .photo)
                        })
                }
            }
                .environment(\.classicOwnerPostReader, post.id)
                .environment(\.allowsPostManagementMenu, false)
                .environment(\.postCompactViewportSize, canvas)
                .environment(\.postOwnerMenuGutter, audience == nil ? 0 : (managesOriginals ? 44 : audienceMenuGutter))
                .environment(\.friendStoryPlaybackEnabled, store.selectedID == record.id && !isCardLiftActive)
                .background(ExperiencePagerVerticalBounceGuard())
                .mapNotebookPublishedPickup(readerLift(for: record), organizing: drag?.isEditingMap == true)
                .overlay(alignment: .topTrailing) {
                    if let audience {
                        publicationMenu(record, audience: audience, overVideo: record.photos.count == 1)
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

#if DEBUG && targetEnvironment(simulator)
    @ViewBuilder
    private func readingCaption(_ record: MapEditablePostRecord, body: String, hasPhotos: Bool) -> some View {
        let text = Text(body)
            .font(.subheadline)
            .foregroundStyle(palette.primary)
            .lineSpacing(2)
            .lineLimit(isExpanded || !hasPhotos ? nil : 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        if store.supportsEntryTitle, canEditContent(record) {
            Button { beginNotebookEditing(record, focus: .caption(record.id)) } label: {
                text.multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit the text of this entry")
            .accessibilityIdentifier("maptalk.editable-post.read-caption")
        } else {
            text
        }
    }
#endif

    private func prepareLeadingPage() {
        // Opening an original is a read. It never allocates a private draft;
        // a private sibling still prepares its ordinary + slot when selected.
        guard let selected = store.selectedRecord, selected.isDraft, canEditContent(selected) else { return }
        if let first = profileStartingPost, first.visibility != .privateOnly || first.capsuleId != nil { return }
        if store.supportsNotebookEditing { store.ensureLeadingNotebookDraft() }
        else { store.ensureLeadingDraftAtSelectedPlace() }
    }

    @ViewBuilder
    private func placePostProgress(_ record: MapEditablePostRecord, pages: [MapEditablePostRecord]) -> some View {
        if pages.count > 1 {
            let id = swipePageIDs == nil ? record.id : (pagerID ?? record.id)
            let selected = pages.firstIndex { $0.id == id } ?? 0
            let addPage = allowsContentEditing ? pages.firstIndex {
                store.supportsNotebookEditing ? !store.isNotebookEntry($0) : store.isTransientDraft($0.id)
            } : nil
            let ink = publishedVideoReachesBottom ? UIColor.white : UIColor(palette.primary)
            MapPostPageControl(count: pages.count, page: selected,
                activeColor: ink.withAlphaComponent(0.78), inactiveColor: ink.withAlphaComponent(0.23),
                accessibilityID: "maptalk.editable-post.page-control",
                addPage: addPage) { index, scrubbing in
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

#if DEBUG && targetEnvironment(simulator)
    private func header(_ record: MapEditablePostRecord, composing: Bool) -> some View {
        HStack(spacing: 6) {
            if composing {
                if store.supportsEntryTitle { notebookTitleField(record) }
                else { placeField(record) }
            } else {
                Text(environment.currentUser.handle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(readerLift(for: record))
                    .accessibilityIdentifier("maptalk.editable-post.author")
                    .accessibilityHint(Text(canLift(record) ? "Touch and hold to move this Post to the map" : ""))
            }
            if composing {
                postOwnerActions(record, composing: true)
            } else if canEditContent(record) || (allowsContentEditing && store.publicationAudience(for: record) != nil) {
                // Reserve the trailing controls' width, not their 44 pt tap height.
                // The author's first baseline then stays put across Unpublish.
                Color.clear.frame(width: (canEditContent(record) ? 44 : 0)
                    + (store.publicationAudience(for: record) == nil ? 0 : audienceMenuGutter), height: 0)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func postOwnerActions(_ record: MapEditablePostRecord, composing: Bool) -> some View {
        HStack(spacing: 6) {
            if canEditContent(record) {
                MapPostEditButton(isEditing: composing) {
                    guard store.selectedID == record.id, store.changingPublicationID != record.id else { return }
                    if composing, !store.finishComposing(record.id) { return }
                    setEditorFocus(nil)
                    requestedFocus = nil
                    selectedVideo = nil
                    videoRequest = UUID()
                    editingRecordID = composing ? nil : record.id
                    if composing { prepareLeadingPage() }
                }
                .disabled(isCardLiftActive || store.changingPublicationID == record.id
                          || (composing && !store.canFinishComposing(record)))
                .accessibilityIdentifier(composing ? "maptalk.editable-post.done-editing" : "maptalk.editable-post.edit-toggle")
            }
            if allowsContentEditing, let audience = store.publicationAudience(for: record) {
                publicationMenu(record, audience: audience)
            }
        }
    }
#endif

    private func publicationMenu(_ record: MapEditablePostRecord, audience: MapEditablePostAudience,
                                 overVideo: Bool = false) -> some View {
        let notebook = managesOriginals ? environment.mapPostNotebook : store
        let demo = managesOriginals && environment.backend == nil
        let canRevise = managesOriginals && (demo || audience == .privateOnly || record.inlineBubbles?.isEmpty != false)
        let canDelete = managesOriginals || (!store.isTransientDraft(record.id) &&
            (record.isPlacementOnly || store.canDeleteEntry(record.id)))
        return MapPostPublicationMenu(audience: audience, overVideo: overVideo,
            canPublish: !managesOriginals && record.isDraft && audience == .privateOnly,
            supportsFriends: demo || (notebook.supportsFriendsPublication &&
                (record.hasAttachedBubble != true || notebook.canShareOriginalBubble(record))),
            edit: canRevise ? {
                guard let post = originalProvider?(record.id), store.selectedID == record.id else { return }
                var revision = MapEditablePostPreviewStore.layoutRecords([post], at: record.locationID, owner: environment.currentUser.id).first
                revision?.caption = post.inlineBubbleBody ?? post.albumBody ?? post.message ?? ""
                if environment.backend != nil, audience == .privateOnly {
                    revision = notebook.records.first { $0.id == post.id && $0.audience == audience }
                }
                guard let revision else { publicationIssue = "Reopen this Post after syncing."; return }
                editBaseline = revision
                pendingEdit = revision
                onExpand()
            } : nil,
            delete: canDelete ? {
                setEditorFocus(nil)
                confirmation = .delete(MapPostDeletionTarget(record))
            } : nil, isChanging: saving || notebook.changingPublicationID == record.id) { next in
                if next == .friends && audience == .privateOnly {
                    setEditorFocus(nil)
                    let bubbles = record.hasAttachedBubble == true || record.inlineBubbles?.isEmpty == false ||
                        originalProvider?(record.id)?.inlineBubbles?.isEmpty == false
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
        let live = managesOriginals ? originalProvider?(id).map { MapEditablePostAudience($0.visibility) }
            : store.publicationAudience(for: selected)
        guard live == current else { return }
        let notebook = managesOriginals ? environment.mapPostNotebook : store
        finishAlbumRemoval()
        if !includesOriginalPosts { publishedHere.insert(id) }
        performAction(id) {
            try await notebook.setPostAudience(next, id: id, current: current,
                                               fromProfile: managesOriginals, in: environment)
            if !managesOriginals, store.selectedID == id { close() }
        }
    }

    private func performAction(_ id: UUID, action: @escaping @MainActor () async throws -> Void) {
        guard store.selectedID == id, !saving else { return }
        setEditorFocus(nil)
        requestedFocus = nil
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do { try await action() }
            catch is CancellationError { }
            catch { if store.selectedID == id { publicationIssue = error.localizedDescription } }
        }
    }

    private func endEditing() {
        if let pendingEdit {
            setEditorFocus(nil)
            albumRemoval = nil
            store.cancelRevisionImport(pendingEdit.id)
        }
        pendingEdit = nil
        editBaseline = nil
        confirmation = nil
    }

    private func requestEndEditing() {
        guard !saving else { onExpand(); return }
        setEditorFocus(nil)
        if pendingEdit == editBaseline && albumRemoval == nil && store.importingRecordIDs.isEmpty { endEditing() }
        else { confirmation = .discard }
    }

    private func saveRevision() {
        finishAlbumRemoval()
        guard managesOriginals, let row = pendingEdit, let baseline = editBaseline,
              !store.importingRecordIDs.contains(row.id) else { return }
        if row == baseline { endEditing(); return }
        performAction(row.id) {
            try await environment.mapPostNotebook.saveRevision(row, original: baseline, in: environment)
            if pendingEdit?.id == row.id { endEditing() }
        }
    }

#if DEBUG && targetEnvironment(simulator)
    private func beginNotebookEditing(_ record: MapEditablePostRecord, focus: Field) {
        guard canEditContent(record), !isCardLiftActive, store.selectedID == record.id,
              store.changingPublicationID != record.id else { return }
        selectedVideo = nil
        videoRequest = UUID()
        requestedFocus = focus
        editingRecordID = record.id
    }

    private func notebookReadingTitle(_ record: MapEditablePostRecord, title: String) -> some View {
        let label = Text(title)
            .font(.subheadline)
            .foregroundStyle(palette.primary)
            .lineLimit(isExpanded ? nil : 2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        return Group {
            if canEditContent(record) {
                Button { beginNotebookEditing(record, focus: .title(record.id)) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit this entry’s optional title")
                    .accessibilityIdentifier("maptalk.editable-post.read-title")
            } else {
                label
            }
        }
        .gesture(readerLift(for: record))
    }
#endif

    private func readerLift(for record: MapEditablePostRecord) -> MapEditablePostCardLiftGesture {
        .reader(record.id, drag: drag, enabled: canLift(record)) { setEditorFocus(nil) }
    }

    private func notebookTitleField(_ record: MapEditablePostRecord, albumStyle: Bool = false) -> some View {
        TextField("Title", text: Binding(get: {
            editableRow(record.id)?.title ?? ""
        }, set: { value in
            edit(record.id) { $0.title = value.isEmpty ? nil : value }
        }))
        .font(albumStyle ? .title3.weight(.semibold) : .headline.weight(.semibold))
        .foregroundStyle(palette.primary)
        .focused($focusedField, equals: .title(record.id))
        .submitLabel(.next)
        .onSubmit { setEditorFocus(.caption(record.id)) }
        .accessibilityLabel("Title")
        .accessibilityIdentifier("maptalk.editable-post.title")
    }

    private func placeField(_ record: MapEditablePostRecord, albumStyle: Bool = false) -> some View {
        TextField("Title", text: binding(record.id, \.placeName))
                .font(albumStyle ? .title3.weight(.semibold) : .headline.weight(.semibold))
                .foregroundStyle(palette.primary)
                .focused($focusedField, equals: .place(record.id))
                .submitLabel(.next)
                .onSubmit { setEditorFocus(.caption(record.id)) }
                .accessibilityLabel("Title")
                .accessibilityIdentifier("maptalk.editable-post.place")
    }

    @ViewBuilder private func captionField(_ record: MapEditablePostRecord, albumStyle: Bool = false) -> some View {
        if usesInlineEditor(record) {
            MapPostAuthorPlainCaption(document: inlineDocument(record.id),
                focus: Binding(get: { inlineCaptionFocus == record.id }, set: { wants in
                    if wants, store.selectedID == record.id { inlineCaptionFocus = record.id }
                    else if !wants, inlineCaptionFocus == record.id { inlineCaptionFocus = nil }
                }), albumStyle: albumStyle)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading)
        } else {
            TextField("Write something…", text: binding(record.id, \.caption), axis: .vertical)
            .font(albumStyle ? .body : .subheadline)
            .foregroundStyle(palette.primary)
            .lineSpacing(2)
            .lineLimit(nil)
            .focused($focusedField, equals: .caption(record.id))
            .submitLabel(.done)
            .onSubmit { setEditorFocus(nil) }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading)
            .accessibilityLabel("Post caption")
            .accessibilityIdentifier("maptalk.editable-post.caption")
        }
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
        guard record.audience == .privateOnly, record.hasAttachedBubble == true || record.legacyBubbleMemberIDs != nil,
              let backend = environment.backend, let original = backend.ownedMemories[record.id],
              original.ownerId == environment.currentUser.id,
              let frozen = backend.readableOwnerLegacyMemberIDs(in: original) else { return nil }
        return editing ? record.legacyBubbleMemberIDs : (record.legacyBubbleMemberIDs ?? frozen)
    }

    private func showsNotebookBubble(_ record: MapEditablePostRecord, editing: Bool) -> Bool {
        if editing, store.selectedID != record.id || !canEditContent(record) { return false }
        if record.hasAttachedBubble == true || record.legacyBubbleMemberIDs != nil {
            guard let ids = readableLegacyIDs(record, editing: editing) else { return false }
            return editing || !ids.isEmpty
        }
        return editing ? store.supportsInlinePostBubbles : record.inlineBubbles?.isEmpty == false
    }

    @ViewBuilder private func notebookBubble(_ record: MapEditablePostRecord, editing: Bool) -> some View {
        if record.hasAttachedBubble == true || record.legacyBubbleMemberIDs != nil {
            legacyBubble(record, editing: editing)
        } else {
            MapPostAuthorBubbleControl(parentID: record.id, parentTitle: record.notebookDisplayTitle, document: inlineDocument(record.id),
                editing: editing, canChange: editing && canEditContent(record) && store.supportsInlinePostBubbles,
                dark: palette.colorScheme == .dark, coordinate: record.coordinate, onOpen: { setEditorFocus(nil) })
        }
    }

    @ViewBuilder private func legacyBubble(_ record: MapEditablePostRecord, editing: Bool) -> some View {
        if let ids = readableLegacyIDs(record, editing: editing), let backend = environment.backend,
           let parent = backend.ownedMemories[record.id], parent.ownerId == environment.currentUser.id,
           parent.visibility == "private", let cluster = parent.cluster, cluster.id == record.id {
            MapOriginalBubbleControl(parentID: record.id, parentTitle: record.notebookDisplayTitle, cluster: cluster, ids: ids, editing: editing,
                                     enabled: canEditContent(record), backend: backend, coordinate: record.coordinate) { updated in
                guard store.selectedID == record.id, let current = editableRow(record.id),
                      current.legacyBubbleMemberIDs == ids, canEditContent(current) else { return }
                edit(record.id) { $0.legacyBubbleMemberIDs = updated }
            }
        }
    }

#if DEBUG && targetEnvironment(simulator)
    private func editingPhotos(_ record: MapEditablePostRecord) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(record.photos) { photo in
                Button { chooseMedia(recordID: record.id, replacing: photo.id) } label: {
                    photoPlaceholder.aspectRatio(1, contentMode: .fit)
                        .overlay {
                            GeometryReader { MapPostNotebookImage(photo: photo, size: $0.size) }
                                .allowsHitTesting(false)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .contentShape(.interaction, Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(photo.isVideo ? "Replace video" : "Replace photo")
                .contextMenu { mediaActions(photo, recordID: record.id) }
                .overlay(alignment: .topTrailing) {
                    Button { edit(record.id) { $0.photos.removeAll { $0.id == photo.id } } } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 19, weight: .medium))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.55))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(photo.isVideo ? "Remove video" : "Remove photo")
                }
            }
            if record.photos.count < 9 {
                addPhotos(recordID: record.id).aspectRatio(1, contentMode: .fit)
            }
        }
        .accessibilityIdentifier("maptalk.editable-post.edit-grid")
    }

    @ViewBuilder
    private func mediaActions(_ photo: MapEditablePostPhoto, recordID: UUID) -> some View {
        Button("Replace", systemImage: "photo") { chooseMedia(recordID: recordID, replacing: photo.id) }
        Button("Remove", systemImage: "trash", role: .destructive) {
            edit(recordID) { $0.photos.removeAll { $0.id == photo.id } }
        }
    }

    private func addPhotos(recordID: UUID) -> some View {
        Button { chooseMedia(recordID: recordID) } label: {
            palette.primary.opacity(0.055)
                .overlay {
                    if store.supportsNotebookEditing {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 22, weight: .light))
                            Text("Add media").font(.caption)
                        }
                        .foregroundStyle(palette.secondary)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 30, weight: .ultraLight))
                            .foregroundStyle(palette.secondary.opacity(0.7))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(store.importingRecordIDs.contains(recordID))
        .accessibilityLabel("Add photos or video")
        .accessibilityIdentifier("maptalk.editable-post.add-photos")
    }

    private var photoPlaceholder: some View { palette.primary.opacity(0.045) }
#endif

    private func chooseMedia(recordID: UUID, replacing id: UUID? = nil) {
        guard store.selectedID == recordID, !store.importingRecordIDs.contains(recordID),
              let record = editableRow(recordID),
              canEditContent(record),
              id != nil || record.photos.count < 9 else { return }
        setEditorFocus(nil)
        if store.previewsPublication {
            // The sample never touches the user's Photos library or writes a media file.
            guard let clip = MapEditablePostPreviewStore.sampleVideo, let video = clip.videoURL else { return }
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
        if pendingEdit?.id == id { return pendingEdit }
        return store.records.first { $0.id == id }
    }

    private func binding(_ id: UUID, _ field: WritableKeyPath<MapEditablePostRecord, String>) -> Binding<String> {
        Binding(get: {
            guard let record = editableRow(id) else { return "" }
            return record[keyPath: field]
        },
                set: { value in edit(id) { $0[keyPath: field] = value } })
    }

    private func edit(_ id: UUID, _ change: (inout MapEditablePostRecord) -> Void) {
        if store.selectedID == id, var revision = pendingEdit, revision.id == id {
            change(&revision)
            pendingEdit = revision
            return
        }
        guard store.selectedID == id, var copy = store.records.first(where: { $0.id == id }), canEditContent(copy) else { return }
        change(&copy)
        store.update(copy)
    }

    private func importMedia(_ items: [PhotosPickerItem]) {
        guard let recordID = pickerRecordID, let record = editableRow(recordID),
              canEditContent(record),
              !store.importingRecordIDs.contains(recordID) else { return }
        // The record owns the transfer, not the temporary expanded/collapsed
        // view. Closing this sheet must not cancel an accepted selection.
        store.importMedia(items, recordID: recordID, replacingID: replacingMediaID,
                          revision: pendingEdit == nil ? nil : $pendingEdit,
                          retainingIn: environment.mapPostNotebook.productionMediaDirectory)
        pickerItems = []
    }

    private func synchronizeEditingState() {
        setEditorFocus(nil)
        editingRecordID = nil
        requestedFocus = nil
        guard allowsContentEditing else {
            // Organizing the map never edits content or exposes a new-page
            // draft. Already accepted media transfers remain owned by the store.
            showsPhotoPicker = false
            pickerItems = []
            pickerRecordID = nil
            replacingMediaID = nil
            if let id = store.selectedID, store.isTransientDraft(id), let first = visibleRecords.first {
                pagerID = first.id
                store.select(first.id)
            }
            return
        }
        if store.selectedRecord?.isPlacementOnly == true {
            return
        }
        if let record = store.selectedRecord, store.showsComposerLayout(for: record, editingRecordID: nil) {
            editingRecordID = record.id
        } else {
            prepareLeadingPage()
        }
    }

    private func close() {
        guard !isCardLiftActive else { return }
        if pendingEdit != nil { requestEndEditing(); return }
        setEditorFocus(nil)
        onClose()
    }

#if DEBUG && targetEnvironment(simulator)
    private func openMedia(_ photo: MapEditablePostPhoto, in record: MapEditablePostRecord) {
        guard !isCardLiftActive, store.selectedID == record.id, !showsComposer(record) else { return }
        guard photo.isVideo else {
            guard isExpanded else { onExpand(); return }
            videoRequest = UUID()
            photoSession = MapNotebookPhotoSession(record: record, opening: photo.id)
            return
        }
        let token = UUID()
        videoRequest = token
        if let url = photo.videoURL, url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
            selectedVideo = photo.id
            return
        }
        Task { @MainActor in
            let url = await store.privatePlaybackURL(recordID: record.id, mediaID: photo.id)
            guard token == videoRequest, store.selectedID == record.id else { return }
            if url != nil { selectedVideo = photo.id }
            else { mediaIssue = "Reconnect and tap the video to retry. Your recording hasn't been removed." }
        }
    }
#endif
}

/// The same author picker as an inline Bubble, but the existing snapshot is
/// the seed. Nothing is created, re-anchored in the caption, or republished.
struct MapOriginalBubbleControl: View {
    let parentID: UUID
    let parentTitle: String?
    let cluster: BackendCluster
    let ids: [UUID]
    let editing: Bool
    let enabled: Bool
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
        .disabled(editing && !enabled)
        .accessibilityLabel(ids.isEmpty ? "Add check-ins" : "Open original Bubble")
        .accessibilityValue("\(ids.count) memories")
        .accessibilityIdentifier("maptalk.editable-post.original-bubble")
        .postMapRemoval(editing && enabled && !ids.isEmpty ? { save([]) } : nil)
        .fullScreenCover(item: $replay) { page in
            OwnerPostBubbleReplay(selection: page, parentIsCurrent: { ids == page.ids },
                authorImport: editing && enabled ? coordinate.map { anchor in
                    .init(coordinate: anchor, budget: 50, catalog: catalog,
                          isCurrent: { enabled && editing && backend.user.id == page.owner && ids == $0 },
                          save: { _, members in save(members) })
                } : nil)
        }
    }
}

enum MapNotebookReaderScope {
    /// A shared profile row is a reader, not an editor for other private siblings.
    /// Keep items whose visibility was explicitly changed in this mounted session.
    static func pages(_ siblings: [MapEditablePostRecord], all: Bool, starting first: RealPost?,
                      selectedID: UUID?, retained: Set<UUID>) -> [MapEditablePostRecord] {
        if all { return siblings } // The owner's map organizer.
        if let first, first.visibility != .privateOnly || first.capsuleId != nil {
            return siblings.filter { $0.audience != .privateOnly || $0.id == first.id || retained.contains($0.id) }
        }
        return siblings.filter { !$0.isPlacementOnly || retained.contains($0.id) || $0.id == selectedID }
    }
}

#if DEBUG && targetEnvironment(simulator)
struct MapPostEditButton: View {
    var isEditing = false
    let action: () -> Void
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        Button(action: action) {
            Text(isEditing ? "Done" : "Edit")
                .font(.subheadline)
                .foregroundStyle(palette.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
#endif

/// The same controls for the same Post. Only a draft has a primary Publish action.
private struct MapPostPublicationMenu: View {
    let audience: MapEditablePostAudience
    let overVideo: Bool
    let canPublish: Bool
    let supportsFriends: Bool
    let edit: (() -> Void)?
    let delete: (() -> Void)?
    let isChanging: Bool
    let select: (MapEditablePostAudience) -> Void
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        HStack(spacing: 2) {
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

#if DEBUG && targetEnvironment(simulator)
/// Private notebook preview. Published originals always use the Posts feed reader.
struct MapPostReadingColumn<Header: View, Caption: View, Bubble: View>: View {
    let author: User
    let createdAt: Date
    let pictures: [MapEditablePostPhoto]
    let playingVideo: UUID?
    let hasCaption: Bool
    let hasBubble: Bool
    let isExpanded: Bool
    let canvas: CGSize
    let onMediaTap: (MapEditablePostPhoto) -> Void
    let onRevealAll: () -> Void
    let stopVideo: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let caption: () -> Caption
    @ViewBuilder let bubble: () -> Bubble
    @Environment(\.postCardPalette) private var palette
    @ScaledMetric(relativeTo: .body) private var captionLineHeight: CGFloat = 23
    private var authorGutter: CGFloat { PostReadingStyle.avatarSize + PostReadingStyle.avatarGap }
    private var readingHeight: CGFloat { max(0, canvas.height - PostReadingStyle.topInset - PostReadingStyle.bottomInset) }

    var body: some View {
        PostRefinedColumnLayout(isCompact: !isExpanded,
                                referenceHeight: readingHeight,
                                previewCaptionHeight: captionLineHeight * 2, leadingInset: authorGutter,
                                showsThirdPhotoRow: isExpanded && pictures.count > 6 && playingVideo == nil) {
            header()
                .frame(minHeight: !hasCaption && !pictures.isEmpty ? PostReadingStyle.avatarSize : nil, alignment: .top)
                .zIndex(1)
                .postContentRole(.header)
            if hasCaption { caption().postContentRole(.caption) }
            if !pictures.isEmpty {
                MapNotebookReadingMedia(pictures: pictures, playingVideo: playingVideo, isExpanded: isExpanded,
                    centersPhoto: !hasCaption, mediaInset: hasCaption ? 0 : authorGutter,
                    onMediaTap: onMediaTap, onRevealAll: onRevealAll, stopVideo: stopVideo)
                    .postContentRole(.media)
            }
            if hasBubble {
                bubble()
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                    .postContentRole(.capsule)
            }
            Text(createdAt.formatted(.relative(presentation: .named)))
                .font(.caption2)
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .frame(minHeight: 44, alignment: .leading)
                .allowsHitTesting(false)
                .postContentRole(.footer)
        }
        .overlay(alignment: .topLeading) {
            PostReadingAuthorAvatar(user: author)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(height: isExpanded ? nil : readingHeight, alignment: .topLeading)
    }
}

/// One actual photo/video renderer across live notebooks and the original comparison:
/// the host chooses geometry, never how a file is opened, hydrated, or hit-tested.
private struct MapNotebookReadingMedia: View {
    let pictures: [MapEditablePostPhoto]
    let playingVideo: UUID?
    let isExpanded: Bool
    var centersPhoto = false
    var mediaInset: CGFloat = 0
    let onMediaTap: (MapEditablePostPhoto) -> Void
    let onRevealAll: () -> Void
    let stopVideo: () -> Void
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        if let media = pictures.first(where: { $0.id == playingVideo }), let url = media.videoURL {
            MapEditablePostVideo(url: url)
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    Button(action: stopVideo) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white, .black.opacity(0.6)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close video")
                }
                .accessibilityIdentifier("maptalk.editable-post.playing-video." + media.id.uuidString)
        } else {
            photos
        }
    }

    @ViewBuilder private var photos: some View {
        if pictures.count == 1, let photo = pictures.first {
            singlePhoto(photo)
        } else {
            PostRefinedPhotoLayout {
                ForEach(Array(pictures.prefix(isExpanded ? 9 : 6).enumerated()), id: \.element.id) { index, photo in
                    photoTile(photo, overflow: !isExpanded && index == 5 ? max(0, pictures.count - 6) : 0)
                }
            }
            .padding(.horizontal, mediaInset)
            .accessibilityIdentifier("maptalk.editable-post.photos")
        }
    }

    private func singlePhoto(_ photo: MapEditablePostPhoto) -> some View {
        // A photo with a caption belongs to its text column. An image on its
        // own is centered, like a published Post. Only the image is tappable.
        PostRefinedSinglePhotoLayout(centersPhoto: centersPhoto, naturalWidthInset: mediaInset * 2) {
            Button { onMediaTap(photo) } label: {
                MapImage(url: photo.isVideo ? photo.posterURL : photo.url) { phase in
                    if case let .success(image) = phase {
                        PostSinglePhotoViewportLayout {
                            image.resizable().scaledToFit()
                        }
                    } else {
                        photoPlaceholder.aspectRatio(4.0 / 3.0, contentMode: .fit)
                            .overlay {
                                if !photo.isVideo {
                                    if case .failure = phase { Image(systemName: "photo").foregroundStyle(palette.secondary) }
                                    else { ProgressView() }
                                }
                            }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if photo.isVideo {
                        Image(systemName: "play.fill").foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 3)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(photo.isVideo ? "View video" : "View photo")
        }
    }

    private func photoTile(_ photo: MapEditablePostPhoto, overflow: Int = 0) -> some View {
        Button {
            if overflow > 0 { onRevealAll() } else { onMediaTap(photo) }
        } label: {
            // The square owns the tap. Its aspect-fill artwork can be much taller
            // than the visible crop, and must never receive a hit in the header.
            photoPlaceholder.overlay {
                GeometryReader { geometry in
                    MapPostNotebookImage(photo: photo, size: geometry.size)
                }
                .allowsHitTesting(false)
            }
            .overlay {
                if overflow > 0 {
                    Rectangle().fill(.black.opacity(0.36))
                    Text("+\(overflow)").font(.title3.weight(.medium)).foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(overflow > 0 ? "Show \(overflow) more photos" : photo.isVideo ? "View video" : "View photo")
    }

    private var photoPlaceholder: some View {
        palette.primary.opacity(0.045)
    }
}


extension MapPostReadingColumn where Bubble == EmptyView {
    init(author: User, createdAt: Date, pictures: [MapEditablePostPhoto], playingVideo: UUID?,
         hasCaption: Bool, isExpanded: Bool, canvas: CGSize,
         onMediaTap: @escaping (MapEditablePostPhoto) -> Void, onRevealAll: @escaping () -> Void,
         stopVideo: @escaping () -> Void, @ViewBuilder header: @escaping () -> Header,
         @ViewBuilder caption: @escaping () -> Caption) {
        self.init(author: author, createdAt: createdAt, pictures: pictures, playingVideo: playingVideo,
                  hasCaption: hasCaption, hasBubble: false, isExpanded: isExpanded, canvas: canvas,
                  onMediaTap: onMediaTap, onRevealAll: onRevealAll, stopVideo: stopVideo,
                  header: header, caption: caption, bubble: { EmptyView() })
    }
}
#endif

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

#if DEBUG && targetEnvironment(simulator)
/// Local preview player, retained while editing and paused when it leaves the
/// page. No autoplay or repeating playback work on the map behind the sheet.
private struct MapEditablePostVideo: View {
    let url: URL
    @State private var player: AVPlayer?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VideoPlayer(player: player)
            .task(id: url) {
                player?.pause()
                let next = AVPlayer(url: url)
                player = next
                if scenePhase == .active { next.play() }
            }
            .onChange(of: scenePhase) { _, phase in if phase != .active { player?.pause() } }
            .onDisappear { player?.pause() }
    }
}
#endif

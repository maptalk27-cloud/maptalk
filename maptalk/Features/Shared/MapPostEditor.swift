import MapKit
import SwiftUI

/// Shared interaction owner. The host supplies its data, placement policy and native
/// sheet/navigation hooks, never a second gesture recognizer or drag state machine.
@MainActor
struct MapPostEditor {
    typealias Target = MapPostOrganizer.Target
    let drag: MapEditablePostPinDrag
    let ownerID: UUID
    /// Only editable maps supply the signed-in account. Browsing needs no write access.
    let editingEnvironment: AppEnvironment?
    private var canEdit: Bool { editingEnvironment?.currentUser.id == ownerID }
    let snapshot: () -> MapEditablePostMapSnapshot
    let store: () -> MapEditablePostPreviewStore
    let enabled: () -> Bool
    let sheetVisible: () -> Bool
    let expanded: () -> Bool
    let previewID: () -> UUID?
    let preview: (UUID, Bool) -> Void
    let dismissPreview: () -> Void
    var create: ((CLLocationCoordinate2D) -> Void)?
    var permits: (CLLocationCoordinate2D) -> Bool = { _ in true }
    var beforeLift: () -> Void = {}
    var beforeOpen: (UUID) -> Bool = { _ in true }
    var didClose: () -> Void = {}
    var didFinish: () -> Void = {}
    var didChange: (MapEditablePostMapSnapshot, MapEditablePostMapSnapshot) -> Void = { _, _ in }
    var didMoveSelection: (MapEditablePostRecord) -> Void = { _ in }
    var usesPlaceNames = false

    private var organizer: MapPostOrganizer {
        .init(drag: drag, store: store(), ownerID: ownerID, usesPlaceNames: usesPlaceNames)
    }

    private func requestDelete(_ record: MapEditablePostRecord) {
        guard canEdit, enabled(), drag.isEditingMap, !drag.isActive, !sheetVisible(),
              snapshot().records.contains(where: { $0.id == record.id }) else { return }
        drag.deletionTarget = MapPostDeletionTarget(record)
    }

    private func deleteOriginal(_ id: UUID) async throws {
        guard let environment = editingEnvironment, environment.currentUser.id == ownerID, drag.isEditingMap, !drag.isActive,
              let target = snapshot().records.first(where: { $0.id == id }) else { throw CancellationError() }
        let layout = store()
        try await environment.mapPostNotebook.deleteMapOriginal(target, owner: ownerID)
        guard environment.currentUser.id == ownerID else { return }
        let previous = layout.mapObservation.snapshot
        layout.forgetDeletedPlacement(id)
        didChange(layout.mapObservation.snapshot, previous)
        if let folder = drag.openFolderID, !snapshot().places.contains(where: { $0.id == folder && $0.count > 1 }) {
            closeFolder()
        }
    }

    func closeFolder() {
        drag.closeFolder()
        didClose()
    }

    var editing: Binding<Bool> {
        Binding(get: { drag.isEditingMap }, set: { start in
            guard canEdit else { return }
            if start { drag.startEditing() } else { finishEditing() }
        })
    }

    func finishEditing() {
        drag.endOrganizing()
        didClose()
        didFinish()
    }

    func select(_ id: UUID) {
        guard enabled(), !drag.isActive else { return }
        if drag.isEditingMap, drag.openFolderID != nil, !sheetVisible() {
            closeFolder()
            return
        }
        // Inspect a single marker in place. Browsing must not create a layout session.
        let current = snapshot()
        if let pin = current.places.first(where: { $0.cover.id == id && $0.count == 1 }) {
            preview(pin.cover.id, false)
            return
        }
        let data = store()
        guard let record = data.records.first(where: { $0.id == id }) else { return }
        let location = record.locationID
        guard data.mapObservation.snapshot.places.contains(where: { $0.id == location && $0.count > 1 })
        else { preview(id, false); return }
        if drag.openFolderID == location, !sheetVisible() { closeFolder(); return }
        if drag.openFolderID != location { drag.folderPage = 0 }
        drag.folderAnchor = drag.projectPlace?(record.coordinate)
        // A host with an existing sheet may defer opening until its dismissal.
        guard beforeOpen(location) else { return }
        drag.folderFrame = .zero
        drag.openFolderID = location
    }

    func annotations(highlight: UUID? = nil) -> some MapContent {
        MapEditablePostAnnotations(snapshot: snapshot(), ownerID: ownerID,
            drag: drag, canEdit: canEdit, openNotebookCollectionID: drag.openFolderID,
            highlightedLocationID: highlight, onRequestDelete: requestDelete,
            onSelectRecord: select)
    }

    var outsideTap: some View {
        let accepts = enabled() && !drag.isActive && !expanded()
        // The previewing grid already handles its backdrop. For a single
        // Post use the existing blank-map observer, never a blocking overlay.
        let preview = sheetVisible()
        let folder = preview ? nil : drag.openFolderID
        return MapNotebookOutsideTap(collectionID: accepts ? folder : nil,
            observesBlankMap: accepts && (preview ? drag.openFolderID == nil : drag.isEditingMap),
            folderFrame: { drag.folderFrame }, titleFrame: { drag.notebookTitleFrame }) { folder, blank in
                guard enabled(), !drag.isActive, !expanded(), drag.openFolderID == folder else { return }
                if sheetVisible() {
                    if blank { dismissPreview() }
                } else if folder != nil { closeFolder() }
                else if blank && drag.isEditingMap { finishEditing() }
            }
    }

    @ViewBuilder var folder: some View {
        if let id = drag.openFolderID, let place = snapshot().places.first(where: { $0.id == id }) {
            let data = store()
            let records = data.mapObservation.snapshot.records.filter { $0.locationID == id }
                .sorted(by: MapEditablePostRecord.folderOrder)
            if !records.isEmpty {
                MapEditablePostFolder(records: records, drag: drag, canEdit: canEdit,
                    groupTitle: MapNotebookTile.folderName(for: place),
                    originOnMap: drag.folderAnchor, page: Binding(get: { drag.folderPage }, set: { drag.folderPage = $0 }),
                    previewID: sheetVisible() ? previewID() : nil,
                    onRename: { name in
                        // The field can resign after the folder closes. Use its original ID.
                        guard canEdit, data.accountID == ownerID else { return }
                        let previous = data.mapObservation.snapshot
                        if data.renameNotebookCollection(id, to: name) {
                            didChange(data.mapObservation.snapshot, previous)
                        }
                    },
                    onRequestDelete: requestDelete, onSelect: { preview($0, true) },
                    onClose: { if sheetVisible() { dismissPreview() } else { closeFolder() } })
                    .id(id)
            }
        }
    }

    private func targets(_ proxy: MapProxy) -> [Target] {
        MapPostOrganizer.targets(snapshot(), using: proxy)
    }

    private func hit(_ point: CGPoint, _ proxy: MapProxy) -> Target? {
        MapPostOrganizer.hit(at: point, in: targets(proxy), openedCollection: drag.openFolderID)
    }

    func hold(proxy: MapProxy, frame: CGRect, top: CGFloat) -> MapPostCreationLongPress {
        guard canEdit else { return MapPostCreationLongPress(isEnabled: false, onBegan: { _, _, _ in }) }
        let editing = drag.isEditingMap
        return MapPostCreationLongPress(isEnabled: (enabled() || drag.isActive) && !drag.isCardLift,
            isDragging: drag.isActive || editing,
            minimumPressDuration: editing ? 0 : MapPostCreationLongPress.sustainedDuration,
            shouldBeginAtPoint: { point in
                if !editing && create != nil { return true }
                return !expanded() && hit(point, proxy) != nil
            },
            excludesWindowPoint: { [weak drag] point in
                guard let drag else { return false }
                return drag.folderFrame.contains(point) || drag.notebookTitleFrame.contains(point)
            },
            preparePinHold: { point in
                drag.pressedTarget = nil
                guard enabled(), !expanded(), let target = hit(point, proxy) else { return nil }
                drag.pressedTarget = target
                drag.startEditing()
                return {
                    guard editing, enabled() else { return }
                    if let place = snapshot().places.first(where: { $0.id == target.locationID }) {
                        select(place.cover.id)
                    }
                }
            },
            onChanged: { if !drag.isCardLift { drag.update(finger: $0) } },
            onEnded: { if !drag.isCardLift { drop($0, proxy: proxy, frame: frame) } },
            onCancelled: { _ in if !drag.isCardLift { drag.cancel() } }
        ) { point, window, offset in
            guard enabled() else { return }
            if let target = drag.pressedTarget ?? hit(point, proxy) {
                lift(target, at: point, window: window, offset: offset, proxy: proxy, frame: frame, top: top)
            } else if !drag.isEditingMap, let coordinate = proxy.convert(point, from: .global) {
                create?(coordinate)
            }
        }
    }

    private func bounds(_ frame: CGRect, top: CGFloat) -> CGRect {
        let measured = drag.sheetFrame.minY
        let bottom = sheetVisible()
            ? (measured > frame.minY && measured < frame.maxY ? measured
                : frame.minY + frame.height * (1 - ProfileCardPagingLayout.postFraction))
            : frame.maxY - 72
        let y = max(frame.minY, top) + 82
        return CGRect(x: frame.minX + 42, y: y, width: max(0, frame.width - 84), height: max(0, bottom - 34 - y))
    }

    private func lift(_ target: Target, at point: CGPoint, window: UIWindow?, offset: CGSize,
                      proxy: MapProxy, frame: CGRect, top: CGFloat) {
        let area = bounds(frame, top: top)
        guard !expanded(), !area.isEmpty, !drag.isActive else { return }
        let data = store()
        guard let id = snapshot().places.first(where: { $0.id == target.locationID })?.cover.id,
              let record = data.records.first(where: { $0.id == id }), !data.isTransientDraft(id) else { return }
        let group = data.mapObservation.snapshot.places.first { $0.id == record.locationID }
        beforeLift()
        organizer.liftPin(record, place: group, at: point, hit: target, targets: targets(proxy),
            tipBounds: area, window: window, windowOffset: offset, using: proxy, allows: permits)
    }

    private func liftOne(_ id: UUID, at point: CGPoint, window: UIWindow, tile: CGRect?,
                         proxy: MapProxy, frame: CGRect, top: CGFloat) {
        guard enabled(), !drag.isActive, !expanded() else { return }
        let data = store()
        guard let record = data.records.first(where: { $0.id == id }), !data.isTransientDraft(id) else { return }
        let area = bounds(frame, top: top)
        guard !area.isEmpty else { return }
        let remainder = data.mapObservation.snapshot.records.filter {
            $0.locationID == record.locationID && $0.id != id
        }.min { MapEditablePostRecord.folderOrder($0, $1) }
        if let tile {
            guard !sheetVisible(), drag.openFolderID == record.locationID else { return }
            beforeLift()
            organizer.liftFromFolder(record, remainder: remainder, at: point, in: window, sourceFrame: tile,
                targets: targets(proxy), bounds: area, canvasFrame: frame, using: proxy, allows: permits)
        } else {
            guard sheetVisible(), previewID() == id else { return }
            beforeLift()
            let tip = CGPoint(x: point.x, y: point.y + PostPlaceMapMarker.markerSize.height / 2)
            let travel = CGRect(x: window.bounds.minX + 42, y: window.safeAreaInsets.top + 82,
                width: max(1, window.bounds.width - 84),
                height: max(1, window.bounds.height - window.safeAreaInsets.top - 116))
            drag.begin(record: record, postCount: 1, finger: point, tip: tip, targets: targets(proxy), bounds: area,
                isCardLift: true, remainingCover: remainder?.mapPinArtwork(usingPlaceName: usesPlaceNames),
                travelBounds: travel) { [permits] point in
                    guard let coordinate = proxy.convert(point, from: .global) else { return false }
                    return permits(coordinate)
                }
            drag.liftPreview.show(record: record.mapPinArtwork(usingPlaceName: usesPlaceNames),
                ownerID: ownerID, at: tip, in: window)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func drop(_ point: CGPoint, proxy: MapProxy, frame: CGRect) {
        guard drag.isActive else { return }
        var release = MapEditablePostPinDrag.Release.cancelled
        defer { if drag.isActive { drag.finish(release) } }
        drag.update(finger: point)
        guard canEdit, enabled(), !expanded(), !drag.isCardLift || drag.canDrop,
              drag.hasMoved, let source = drag.record, frame.contains(drag.dropTip),
              let coordinate = proxy.convert(drag.dropTip, from: .global),
              CLLocationCoordinate2DIsValid(coordinate) else { return }
        let data = store()
        let destination = drag.target?.locationID
        // Revalidate a new location on release, not just at the start of a hold.
        guard destination != nil || permits(coordinate) else { return }
        let selected = previewID().flatMap { id in data.records.first { $0.id == id } }
        let movingSelection = drag.isCardLift ? selected?.id == source.id : selected?.locationID == source.locationID
        let previous = data.mapObservation.snapshot
        release = organizer.commit(source, to: coordinate, joining: destination, using: proxy)
        if case .cancelled = release { return }
        if !drag.isCardLift || drag.isFolderLift { closeFolder() }
        if let id = drag.openFolderID, !data.mapObservation.snapshot.places.contains(where: { $0.id == id && $0.count > 1 }) {
            closeFolder()
        }
        if movingSelection, let current = data.selectedRecord { didMoveSelection(current) }
        didChange(data.mapObservation.snapshot, previous)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func connect(_ proxy: MapProxy, frame: CGRect, top: CGFloat) {
        if !canEdit { drag.clearCardLiftActions() }
        drag.projectPlace = { proxy.convert($0, to: .global) }
        guard canEdit else { return }
        drag.cardLiftBegan = { id, point, window in
            liftOne(id, at: point, window: window, tile: nil, proxy: proxy, frame: frame, top: top)
        }
        drag.folderLiftBegan = { id, point, window, source in
            liftOne(id, at: point, window: window, tile: source, proxy: proxy, frame: frame, top: top)
        }
        drag.cardLiftChanged = { [weak drag] point in
            guard let drag, drag.isCardLift else { return }
            drag.update(finger: point)
            drag.liftPreview.move(to: drag.tip)
        }
        drag.cardLiftEnded = { point in
            if drag.isCardLift { drop(point, proxy: proxy, frame: frame) }
        }
        drag.cardLiftCancelled = { [weak drag] _ in drag?.cancel() }
    }

    func overlay(proxy: MapProxy, frame: CGRect, top: CGFloat) -> some View {
        MapEditablePostDragOverlay(drag: drag, ownerID: ownerID, places: snapshot().places)
            .modifier(MapPostPrompt(target: Binding(
                get: { drag.deletionTarget.map(MapPostConfirmation.delete) },
                set: { if $0 == nil { drag.deletionTarget = nil } }
            )) { action in
                if case .delete(let entry) = action { try await deleteOriginal(entry.id) }
            })
            .onAppear { connect(proxy, frame: frame, top: top) }
            .onChange(of: frame) { _, next in connect(proxy, frame: next, top: top) }
            .onChange(of: top) { _, next in connect(proxy, frame: frame, top: next) }
            .onChange(of: enabled()) { _, _ in connect(proxy, frame: frame, top: top) }
            .onChange(of: drag.openFolderID) { _, _ in connect(proxy, frame: frame, top: top) }
            .onChange(of: sheetVisible()) { _, _ in connect(proxy, frame: frame, top: top) }
            .onChange(of: snapshot().recordIDs) { _, _ in connect(proxy, frame: frame, top: top) }
            .onDisappear { drag.clearCardLiftActions(); drag.cancel() }
    }
}

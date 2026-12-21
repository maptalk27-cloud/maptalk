import Combine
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
    let enabled: () -> Bool
    let sheetVisible: () -> Bool
    let expanded: () -> Bool
    let previewID: () -> UUID?
    let preview: (UUID) -> Void
    let dismissPreview: () -> Void
    var create: ((CLLocationCoordinate2D) -> Void)?
    private var permits: (CLLocationCoordinate2D) -> Bool {
        { [editingEnvironment, ownerID] coordinate in
            guard let environment = editingEnvironment, environment.myMapArchive.currentUserID == ownerID else { return false }
            return environment.myMapArchive.postLocationLibrary.coverage.contains(
                coordinate, currentLocation: MapStartupLocation.usable(environment.location.location.value))
        }
    }
    var beforeLift: () -> Void = {}
    var didMoveSelection: (MapEditablePostRecord) -> Void = { _ in }
    var usesPlaceNames = false

    private var organizer: MapPostOrganizer {
        .init(drag: drag, ownerID: ownerID, usesPlaceNames: usesPlaceNames)
    }

    private func requestDelete(_ record: MapEditablePostRecord) {
        guard canEdit, enabled(), drag.isEditingMap, !drag.isActive, !sheetVisible(),
              snapshot().records.contains(where: { $0.id == record.id }) else { return }
        drag.deletionTarget = MapPostDeletionTarget(record)
    }

    private func deleteOriginal(_ id: UUID) async throws {
        guard let environment = editingEnvironment, environment.currentUser.id == ownerID, drag.isEditingMap, !drag.isActive,
              let target = snapshot().records.first(where: { $0.id == id }) else { throw CancellationError() }
        try await environment.mapPostNotebook.deleteMapOriginal(target, owner: ownerID)
    }

    var editing: Binding<Bool> {
        Binding(get: { drag.isEditingMap }, set: { start in
            guard canEdit else { return }
            if start { drag.startEditing() } else { finishEditing() }
        })
    }

    func finishEditing() {
        drag.endOrganizing()
    }

    func select(_ id: UUID) {
        guard enabled(), !drag.isActive else { return }
        preview(id)
    }

    func annotations(in layer: PostMapLayer) -> some MapContent {
        MapEditablePostAnnotations(layer: layer, ownerID: ownerID,
            drag: drag, canEdit: canEdit, onRequestDelete: requestDelete,
            onSelectRecord: select)
    }

    var outsideTap: some View {
        let accepts = enabled() && !drag.isActive && !expanded()
        return MapNotebookOutsideTap(observesBlankMap: accepts && (sheetVisible() || drag.isEditingMap)) {
            guard enabled(), !drag.isActive, !expanded() else { return }
            if sheetVisible() { dismissPreview() }
            else if drag.isEditingMap { finishEditing() }
        }
    }

    var mapInteractionModes: MapInteractionModes {
        if drag.isCardLift { return [] }
        return drag.isActive ? [.zoom, .rotate] : .all
    }

    func hold(proxy: MapProxy, frame: CGRect, clusters: PostMapClusters) -> MapPostCreationLongPress {
        guard canEdit else { return MapPostCreationLongPress(isEnabled: false, onBegan: { _, _, _ in }) }
        let editing = drag.isEditingMap
        func hit(_ point: CGPoint) -> Target? {
            MapPostOrganizer.hit(at: point, in: MapPostOrganizer.targets(snapshot(), using: proxy, hiding: clusters.hidden))
        }
        return MapPostCreationLongPress(isEnabled: (enabled() || drag.isActive) && !drag.isCardLift,
            minimumPressDuration: editing ? 0 : MapPostCreationLongPress.sustainedDuration,
            shouldBeginAtPoint: { point in
                guard !clusters.covers(point, using: proxy) else { return false }
                if !editing && create != nil { return true }
                return !expanded() && hit(point) != nil
            },
            preparePinHold: { point in
                drag.pressedTarget = nil
                guard enabled(), !expanded(), let target = hit(point) else { return nil }
                drag.pressedTarget = target
                drag.startEditing()
                return {
                    guard editing, enabled() else { return }
                    select(target.postID)
                }
            },
            onChanged: { if !drag.isCardLift { drag.update(finger: $0) } },
            onEnded: { if !drag.isCardLift { drop($0, proxy: proxy, frame: frame) } },
            onCancelled: { _ in if !drag.isCardLift { drag.cancel() } }
        ) { point, window, offset in
            guard enabled() else { return }
            if let target = drag.pressedTarget ?? hit(point) {
                lift(target, at: point, window: window, offset: offset, proxy: proxy, frame: frame)
            } else if !drag.isEditingMap, let coordinate = proxy.convert(point, from: .global) {
                create?(coordinate)
            }
        }
    }

    private func bounds(_ frame: CGRect) -> CGRect {
        let measured = drag.sheetFrame.minY
        let bottom = sheetVisible()
            ? (measured > frame.minY && measured < frame.maxY ? measured
                : frame.minY + frame.height * (1 - ProfileCardPagingLayout.postFraction))
            : frame.maxY - 72
        // The story strip overlays the map; its height must not move a dragged Post.
        return CGRect(x: frame.minX + 42, y: frame.minY, width: max(0, frame.width - 84),
                      height: max(0, bottom - 34 - frame.minY))
    }

    private func lift(_ target: Target, at point: CGPoint, window: UIWindow?, offset: CGSize,
                      proxy: MapProxy, frame: CGRect) {
        let area = bounds(frame)
        guard !expanded(), !area.isEmpty, !drag.isActive else { return }
        guard let record = snapshot().records.first(where: { $0.id == target.postID }) else { return }
        beforeLift()
        organizer.liftPin(record, at: point, hit: target,
            tipBounds: area, window: window, windowOffset: offset, using: proxy, allows: permits)
    }

    private func liftOne(_ id: UUID, at point: CGPoint, window: UIWindow,
                         proxy: MapProxy, frame: CGRect) {
        guard enabled(), !drag.isActive, !expanded() else { return }
        guard let record = snapshot().records.first(where: { $0.id == id }) else { return }
        let area = bounds(frame)
        guard !area.isEmpty else { return }
        guard sheetVisible(), previewID() == id else { return }
        beforeLift()
        let tip = CGPoint(x: point.x, y: point.y + PostPlaceMapMarker.markerSize.height / 2)
        let travel = CGRect(x: window.bounds.minX + 42, y: window.bounds.minY,
            width: max(1, window.bounds.width - 84),
            height: max(1, window.bounds.height - 34))
        drag.begin(record: record, finger: point, tip: tip, bounds: area,
            isCardLift: true,
            travelBounds: travel) { [permits] point in
                guard let coordinate = proxy.convert(point, from: .global) else { return false }
                return permits(coordinate)
            }
        drag.liftPreview.show(record: record.mapPinArtwork(usingPlaceName: usesPlaceNames),
            ownerID: ownerID, at: tip, in: window)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func drop(_ point: CGPoint, proxy: MapProxy, frame: CGRect) {
        guard drag.isActive else { return }
        var release = MapEditablePostPinDrag.Release.cancelled
        defer { if drag.isActive { drag.finish(release) } }
        drag.update(finger: point)
        guard canEdit, enabled(), !expanded(), drag.canDrop,
              drag.hasMoved, let source = drag.record, frame.contains(drag.tip),
              let coordinate = proxy.convert(drag.tip, from: .global),
              CLLocationCoordinate2DIsValid(coordinate) else { return }
        guard permits(coordinate), let notebook = editingEnvironment?.mapPostNotebook,
              notebook.accountID == ownerID,
              let moved = notebook.movePost(source.id, to: coordinate, isDraft: source.isDraft) else { return }
        release = .placed
        if previewID() == moved.id { didMoveSelection(moved) }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func connect(_ proxy: MapProxy, frame: CGRect) {
        guard canEdit else { drag.clearCardLiftActions(); return }
        drag.cardLiftBegan = { id, point, window in
            liftOne(id, at: point, window: window, proxy: proxy, frame: frame)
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

    func overlay(proxy: MapProxy, frame: CGRect) -> some View {
        MapEditablePostDragOverlay(drag: drag, ownerID: ownerID)
            .modifier(MapPostPrompt(target: Binding(
                get: { drag.deletionTarget.map(MapPostConfirmation.delete) },
                set: { if $0 == nil { drag.deletionTarget = nil } }
            )) { action in
                if case .delete(let entry) = action { try await deleteOriginal(entry.id) }
            })
            .onAppear { connect(proxy, frame: frame) }
            .onChange(of: frame) { _, next in connect(proxy, frame: next) }

            .onChange(of: enabled()) { _, _ in connect(proxy, frame: frame) }
            .onChange(of: sheetVisible()) { _, _ in connect(proxy, frame: frame) }
            .onChange(of: snapshot().recordIDs) { _, _ in connect(proxy, frame: frame) }
            .onDisappear { drag.clearCardLiftActions(); drag.cancel() }
    }
}

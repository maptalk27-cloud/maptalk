#if DEBUG && targetEnvironment(simulator)
import Testing
import UIKit
@testable import maptalk

@MainActor
struct MapNotebookMergeMotionTests {
    @Test
    func existingLiftLandsItsPictureAtTheDestinationInWindowCoordinates() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let lift = MapEditablePostLiftPreview()
        let offset = CGSize(width: 9, height: 21)
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 190, y: 300), in: window,
                  windowOffset: offset, postCount: 3)
        let tile = try #require(window.subviews.last)
        #expect(tile.bounds.size == PostPlaceMapMarker.markerSize)
        let before = tile.center
        let slot = PostPlaceMapMarker.photoRect(at: CGPoint(x: 145, y: 210))
        let picture = PostPlaceMapMarker.photoRect
        #expect(slot.size == picture.size)
        lift.merge(into: slot)
        if UIAccessibility.isReduceMotionEnabled {
            #expect(tile.center == before && tile.transform.isIdentity)
        } else {
            #expect(abs(picture.width * tile.transform.a - slot.width) < 0.01)
            #expect(abs(picture.height * tile.transform.d - slot.height) < 0.01)
            #expect(abs(tile.center.x - (slot.midX + offset.width)) < 0.01)
            let pictureCenterY = tile.center.y + (picture.midY - tile.bounds.midY) * tile.transform.d
            #expect(abs(pictureCenterY - (slot.midY + offset.height)) < 0.01)
            #expect(tile.mask != nil)
        }
        #expect(tile.alpha == 0)
    }

    @Test
    func beginningAnotherLiftDuringMergeDoesNotRemoveTheNewLift() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let lift = MapEditablePostLiftPreview()
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 170, y: 310), in: window)
        let old = try #require(window.subviews.last)
        var arrivals = 0
        lift.merge(into: CGRect(x: 160, y: 240, width: 14, height: 14)) { arrivals += 1 }
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 250, y: 330), in: window)
        let replacement = try #require(window.subviews.last)
        #expect(replacement !== old && old.superview == nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(arrivals == 1)
        #expect(replacement.superview === window && replacement.alpha == 1)
        lift.move(to: CGPoint(x: 251, y: 340))
        #expect(replacement.center == CGPoint(x: 251, y: 340 - PostPlaceMapMarker.markerSize.height / 2))
    }

    @Test
    func canPassOverACollectionAndBackOutBeforeTheHandoff() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let lift = MapEditablePostLiftPreview()
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 170, y: 310), in: window)
        let cover = try #require(window.subviews.last)
        let start = cover.center
        lift.showDestinationBeneathCover(true)
        #expect(cover.alpha < 1 && cover.center == start && cover.transform.isIdentity)
        lift.showDestinationBeneathCover(false)
        #expect(cover.alpha == 1 && cover.center == start && cover.transform.isIdentity)
        var arrived = false
        lift.merge(into: CGRect(x: 180, y: 253, width: 14, height: 14)) { arrived = true }
        #expect(!arrived)
        try await Task.sleep(for: .milliseconds(450))
        #expect(arrived && cover.superview == nil)
    }

    private func entry() -> MapEditablePostRecord {
        .init(id: UUID(), locationID: UUID(), latitude: 47.61, longitude: -122.33,
              placeName: "", caption: "Note", photos: [], audience: .privateOnly, createdAt: Date())
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
import Testing
import UIKit
@testable import maptalk

@MainActor
struct MapNotebookLiftMotionTests {
    @Test
    func existingLiftLandsItsPictureAtTheDestinationInWindowCoordinates() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let lift = MapEditablePostLiftPreview()
        let offset = CGSize(width: 9, height: 21)
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 190, y: 300), in: window,
                  windowOffset: offset)
        let tile = try #require(window.subviews.last)
        #expect(tile.bounds.size == PostPlaceMapMarker.markerSize)
        let before = tile.center
        let tip = CGPoint(x: 145, y: 210)
        lift.settle(at: tip)
        if UIAccessibility.isReduceMotionEnabled {
            #expect(tile.center == before)
        } else {
            #expect(tile.center == CGPoint(x: tip.x + offset.width, y: tip.y + offset.height - tile.bounds.height / 2))
        }
        #expect(tile.transform.isIdentity && tile.mask == nil)
        #expect(tile.alpha == 0)
    }

    @Test
    func beginningAnotherLiftDuringLandingDoesNotRemoveTheNewLift() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let lift = MapEditablePostLiftPreview()
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 170, y: 310), in: window)
        let old = try #require(window.subviews.last)
        lift.settle(at: CGPoint(x: 160, y: 240))
        lift.show(record: entry(), ownerID: UUID(), at: CGPoint(x: 250, y: 330), in: window)
        let replacement = try #require(window.subviews.last)
        #expect(replacement !== old && old.superview == nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(replacement.superview === window && replacement.alpha == 1)
        lift.move(to: CGPoint(x: 251, y: 340))
        #expect(replacement.center == CGPoint(x: 251, y: 340 - PostPlaceMapMarker.markerSize.height / 2))
    }

    private func entry() -> MapEditablePostRecord {
        .init(id: UUID(), locationID: UUID(), latitude: 47.61, longitude: -122.33,
              placeName: "", caption: "Note", photos: [], audience: .privateOnly, createdAt: Date())
    }
}
#endif

import Foundation
import MapKit
import SwiftUI
import Testing
@testable import maptalk

@MainActor
struct MapFriendPointerCameraTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func forcedProjectionRefreshDoesNotRestartQuietTime() {
        let store = MapFriendPointerCamera(uptime: 100)
        let pose = camera()
        store.observe(pose, now: now, uptime: 100)
        let region = MKCoordinateRegion(center: pose.centerCoordinate,
                                        span: .init(latitudeDelta: 1, longitudeDelta: 1))
        store.observe(pose, projectedPoint: .init(x: 20, y: 30), region: region,
                      now: now.addingTimeInterval(5), uptime: 105, force: true)
        #expect(store.projectedPoint == CGPoint(x: 20, y: 30))
        #expect(store.region?.span.latitudeDelta == 1)
        #expect(store.timeUntilStill(for: 6, at: 105) == 1)
        #expect(store.hasBeenStill(for: 6, at: 106))
    }

    @Test
    func throttledMotionCountsButItsDuplicateDoesNotExtendDeadline() {
        let store = MapFriendPointerCamera(uptime: 100)
        let original = camera()
        let moved = camera(latitude: 47.7)
        store.observe(original, now: now, uptime: 100)
        store.observe(moved, now: now.addingTimeInterval(0.01), uptime: 100.01)
        store.observe(moved, now: now.addingTimeInterval(0.02), uptime: 100.02)
        #expect(store.camera == original, "Both rapid updates remain publication-throttled")
        #expect(abs(store.timeUntilStill(for: 6, at: 106) - 0.01) < 0.000_001)
        #expect(store.hasBeenStill(for: 6, at: 106.01))
    }

    @Test
    func lazyProjectionSkipsThrottledTicksButStillTracksMotion() {
        let store = MapFriendPointerCamera(uptime: 100)
        let original = camera()
        let moved = camera(latitude: 47.7)
        var projections = 0
        store.observe(original, now: now, uptime: 100) {
            projections += 1
            return CGPoint(x: 10, y: 20)
        }
        store.observe(moved, now: now.addingTimeInterval(0.01), uptime: 100.01) {
            projections += 1
            return CGPoint(x: 30, y: 40)
        }
        #expect(projections == 1)
        #expect(store.camera == original)
        #expect(store.projectedPoint == CGPoint(x: 10, y: 20))
        #expect(abs(store.timeUntilStill(for: 6, at: 106) - 0.01) < 0.000_001)

        store.observe(moved, now: now.addingTimeInterval(0.02), uptime: 100.02, force: true) {
            projections += 1
            return CGPoint(x: 30, y: 40)
        }
        #expect(projections == 2, "A settled refresh bypasses the publication throttle")
        #expect(store.camera == moved)
        #expect(store.projectedPoint == CGPoint(x: 30, y: 40))
        #expect(store.hasBeenStill(for: 6, at: 106.01))
    }

    @Test
    func hiddenPointerSkipsProjectionAndVisibleForceRefreshRestoresIt() {
        let store = MapFriendPointerCamera(uptime: 100)
        store.observe(camera(), projectedPoint: CGPoint(x: 10, y: 20), now: now, uptime: 100)
        let moved = camera(heading: 90)
        let region = MKCoordinateRegion(center: moved.centerCoordinate,
                                        span: .init(latitudeDelta: 1, longitudeDelta: 1))
        var projections = 0
        store.observe(moved, region: region, now: now.addingTimeInterval(1), uptime: 101,
                      force: true, projectsPointer: false) {
            projections += 1
            return CGPoint(x: 30, y: 40)
        }
        #expect(projections == 0, "Even a forced hidden snapshot must not project")
        #expect(store.camera == moved)
        #expect(store.region?.span.latitudeDelta == 1)
        #expect(store.projectedPoint == nil)
        #expect(store.timeUntilStill(for: 6, at: 106) == 1)

        store.observe(moved, region: region, now: now.addingTimeInterval(1.01), uptime: 101.01,
                      force: true, projectsPointer: true) {
            projections += 1
            return CGPoint(x: 30, y: 40)
        }
        #expect(projections == 1)
        #expect(store.projectedPoint == CGPoint(x: 30, y: 40))
        #expect(store.hasBeenStill(for: 6, at: 107), "Visibility changes are not camera motion")
    }

    @Test
    func lateMotionLeavesARemainingWaitInsteadOfLosingTheOffer() {
        let store = MapFriendPointerCamera(uptime: 100)
        store.observe(camera(), now: now, uptime: 100)
        store.observe(camera(heading: 45), now: now.addingTimeInterval(5.9), uptime: 105.9)
        // The task's original six-second wake is too early, but its next sleep
        // can use this remainder without waiting for another published revision.
        let firstWake: TimeInterval = 106
        let remaining = store.timeUntilStill(for: 6, at: firstWake)
        #expect(abs(remaining - 5.9) < 0.000_001)
        #expect(store.hasBeenStill(for: 6, at: firstWake + remaining))
    }

    @Test
    func everyCameraPoseDimensionRestartsTheQuietInterval() {
        let store = MapFriendPointerCamera(uptime: 100)
        let poses = [camera(), camera(latitude: 48), camera(longitude: -123),
                     camera(distance: 30_000), camera(heading: 90), camera(pitch: 40)]
        for (index, pose) in poses.enumerated() {
            let uptime = 100 + Double(index) * 10
            store.observe(pose, now: now.addingTimeInterval(Double(index) * 10), uptime: uptime)
            #expect(store.timeUntilStill(for: 6, at: uptime) == 6)
            #expect(!store.hasBeenStill(for: 6, at: uptime + 5))
            #expect(store.hasBeenStill(for: 6, at: uptime + 6))
        }
    }

    @Test
    func wallClockChangesDoNotAffectMonotonicQuietTime() {
        let store = MapFriendPointerCamera(uptime: 100)
        let pose = camera()
        store.observe(pose, now: now, uptime: 100)
        store.observe(pose, now: now.addingTimeInterval(-3_600), uptime: 103, force: true)
        #expect(store.timeUntilStill(for: 6, at: 104) == 2)
        store.observe(pose, now: now.addingTimeInterval(3_600), uptime: 105, force: true)
        #expect(store.hasBeenStill(for: 6, at: 106))
    }

    @Test
    func quietTimeIsBoundedBeforeAndAfterItsDeadline() {
        let store = MapFriendPointerCamera(uptime: 100)
        #expect(store.timeUntilStill(for: 6, at: 99) == 6)
        #expect(store.timeUntilStill(for: 6, at: 100) == 6)
        #expect(store.timeUntilStill(for: 6, at: 500) == 0)
    }

    private func camera(latitude: Double = 47.6062, longitude: Double = -122.3321,
                        distance: Double = 20_000, heading: Double = 0, pitch: Double = 0) -> MapCamera {
        MapCamera(centerCoordinate: .init(latitude: latitude, longitude: longitude),
                  distance: distance, heading: heading, pitch: pitch)
    }
}

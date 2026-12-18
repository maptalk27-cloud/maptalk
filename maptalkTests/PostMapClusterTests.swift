#if DEBUG && targetEnvironment(simulator)
import MapKit
import SwiftUI
import Testing
@testable import maptalk

@MainActor
struct PostMapClusterTests {
    private func pin(_ x: Double, _ y: Double = 0, count: Int = 1) -> PostMapPin {
        .init(id: UUID(), coordinate: .init(latitude: y, longitude: x), count: count)
    }

    private func layout(_ pins: [PostMapPin], scale: Double = 1) -> PostMapClusters {
        PostMapClusters(pins, size: .init(width: 390, height: 840), project: {
            CGPoint(x: 100 + $0.longitude * scale, y: 300 + $0.latitude * scale)
        })
    }

    @Test func zoomSeparatesPlacesWithoutSplittingTheirPages() throws {
        let a = pin(0, count: 3), b = pin(18, count: 2)
        let compact = layout([a, b])
        let stack = try #require(compact.stacks.first)
        #expect(stack.count == 5)
        #expect(stack.anchor == a)
        #expect(compact.hidden == [a.id, b.id])
        #expect(layout([a, b], scale: 4).hidden.isEmpty)
        #expect(layout([a]).stacks.isEmpty)
        #expect(compact.matching([b]).stacks.isEmpty)
    }

    @Test func flightSamplesBeforeLandingWithoutRedrawingForEveryFrame() {
        let sampler = PostMapClusters.FlightSampler()
        let center = CLLocationCoordinate2D(latitude: 47, longitude: -122)
        #expect(sampler.sample(.init(centerCoordinate: center, distance: 1200), now: 0))
        #expect(!sampler.sample(.init(centerCoordinate: center, distance: 1300), now: 0.016))
        #expect(sampler.distance == 1200)
        #expect(sampler.sample(.init(centerCoordinate: center, distance: 2400), now: 0.09))
        let pins = [pin(0), pin(36)]
        let merged = layout(pins)
        #expect(!merged.sameGroups(as: layout(pins, scale: 2)))
        #expect(merged.sameGroups(as: layout(pins, scale: 0.8)))
        sampler.reset()
        #expect(sampler.distance == nil)
        #expect(sampler.sample(.init(centerCoordinate: center, distance: 1700), now: 0.10))
    }

    @Test func zoomOutKeepsLoadedCoversAndMovesBothToTheMiddle() throws {
        let a = pin(0, count: 2), b = pin(36, 16)
        var next = layout([a, b])
        next.transition(from: layout([a, b], scale: 2), expanding: false) {
            CGPoint(x: 100 + $0.longitude, y: 300 + $0.latitude)
        }
        let merge = try #require(next.motion)
        #expect(merge.ends[[a.id]] == CGSize(width: 18, height: 8))
        #expect(merge.ends[[b.id]] == CGSize(width: -18, height: -8))
        #expect(next.displays(a.id) && next.displays(b.id))
        next.motion = nil
        #expect(!next.displays(a.id) && !next.displays(b.id))
        var steady = layout([a, b])
        steady.transition(from: next, expanding: false) { _ in .zero }
        #expect(steady.motion == nil)
        steady.transition(from: layout([a]), expanding: false) { _ in .zero }
        #expect(steady.motion == nil)
    }

    @Test func mergingTwoStacksDoesNotResurrectHiddenMembers() throws {
        let a = pin(0), b = pin(2), c = pin(39), d = pin(40)
        let pins = [a, b, c, d]
        var next = layout(pins)
        next.transition(from: layout(pins, scale: 2), expanding: false) {
            CGPoint(x: 100 + $0.longitude, y: 300 + $0.latitude)
        }
        let motion = try #require(next.motion)
        #expect(motion.outgoing.map(\.id) == [a.id, c.id])
        #expect(motion.ends.count == 2)
        #expect(!pins.contains { next.displays($0.id) })
        #expect(motion.starts[[a.id, b.id, c.id, d.id]] == .zero)
    }

    @Test func stackUsesScreenCenterIndependentlyOfCoverAndPostCounts() throws {
        let a = pin(0, 12, count: 40), b = pin(20, 0), c = pin(8, 2)
        let size = CGSize(width: 390, height: 840)
        func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
            .init(x: 110 + coordinate.longitude, y: 300 + coordinate.latitude)
        }
        func unproject(_ point: CGPoint) -> CLLocationCoordinate2D {
            .init(latitude: point.y - 300, longitude: point.x - 110)
        }
        for pins in [[a, b, c], [b, c, a]] {
            let original = PostMapClusters(pins, size: size, unproject: unproject, project: project)
            let stack = try #require(original.stacks.first)
            #expect(stack.coordinate.longitude == 10)
            #expect(stack.coordinate.latitude == 6)
            #expect(stack.count == 42)
            #expect(stack.members == pins)
            var expanded = original.expanding(stack, scale: 10, size: size, unproject: unproject, project: project)
            #expect(expanded.hidden.isEmpty)
            expanded.transition(from: original, expanding: true, project: project)
            let split = try #require(expanded.motion)
            #expect(split.outgoing.map(\.id) == [stack.id])
            #expect(split.starts[[a.id]] == CGSize(width: 10, height: -6))
            #expect(split.starts[[b.id]] == CGSize(width: -10, height: 6))
            var collapsed = original
            collapsed.transition(from: expanded, expanding: false, project: project)
            #expect(collapsed.motion?.ends == split.starts)
            #expect(collapsed.motion?.starts == split.ends)
        }
    }

    @Test func previewKeepsTightSubgroupsAndUnrelatedStacksIntact() throws {
        let a = pin(0), b = pin(2), c = pin(24), d = pin(100), e = pin(119)
        let overview = layout([a, b, c, d, e])
        let stack = try #require(overview.stacks.first)
        let expanded = overview.expanding(stack, scale: 4, size: .init(width: 390, height: 840),
            unproject: { .init(latitude: 0, longitude: $0.x - 100) },
            project: { .init(x: 100 + $0.longitude, y: 300) })
        #expect(expanded.hidden == [a.id, b.id, d.id, e.id])
        #expect(expanded.stacks.first { $0.id == a.id }?.coordinate.longitude == 1)
        #expect(PostMapClusters.zoomDuration(scale: 8) > PostMapClusters.zoomDuration(scale: 2))
        #expect(PostMapClusters.zoomDuration(scale: 300) < 0.85)
    }

    @Test func stableAnchorsDoNotChainAcrossAStreetOrSnapToGridLines() {
        let a = pin(0), b = pin(40), c = pin(80), d = pin(120)
        let result = layout([a, b, c, d])
        #expect(result.stacks.map(\.anchor) == [a, c])
        #expect(result.stacks.map(\.count) == [2, 2])
        #expect(layout([a, pin(1, 60)]).stacks.isEmpty)
        #expect(layout([a, pin(8, 5)]).stacks.count == 1)
    }

    @Test func panningPastAnyEdgeKeepsTheWholeStackTogether() {
        let pins = [pin(0), pin(-48, -53), pin(48, 53)]
        for center in [CGPoint(x: -18, y: 350), CGPoint(x: 408, y: 350),
                       CGPoint(x: 160, y: -15), CGPoint(x: 160, y: 880)] {
            let result = PostMapClusters(pins, size: .init(width: 390, height: 840), project: {
                CGPoint(x: center.x + $0.longitude, y: center.y + $0.latitude)
            })
            #expect(result.stacks.first?.members == pins)
            #expect(result.hidden.count == 3)
        }
    }

    @Test func noProjectionOrOffscreenPinsDoNotSwallowVisibleMarkers() {
        let pins = [pin(0), pin(1)]
        let size = CGSize(width: 390, height: 840)
        #expect(PostMapClusters(pins, size: size, project: { _ in nil }).hidden.isEmpty)
        #expect(PostMapClusters(pins, size: size, project: { _ in CGPoint(x: -200, y: 20) }).hidden.isEmpty)
        #expect(layout([pin(0), pin(0)]).stacks.count == 1)
    }
}
#endif

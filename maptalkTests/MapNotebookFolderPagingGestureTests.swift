#if DEBUG && targetEnvironment(simulator)
import Testing
import UIKit
@testable import maptalk

@MainActor
struct MapNotebookFolderPagingGestureTests {
    @Test func horizontalPagerGetsTheSwipeBeforeAnOrganizingTileLift() {
        let lift = MapEditablePostCardLiftGesture(tracksOriginalPress: true, onOrganizingHold: {}) { _, _, _ in }
        let surface = MapEditablePostFolderTouchSurface(lift: lift, isOrganizing: true,
                                                        pagesHorizontally: true, onTap: {})
        let coordinator = surface.makeCoordinator()
        let organizingHold = coordinator.holdDuration
        #expect(organizingHold > 0)
        #expect(coordinator.panState.isEnabled && coordinator.panState.verticalPickupOnly)
        let pager = UIScrollView()
        let tile = UIView()
        pager.addSubview(tile)
        tile.addGestureRecognizer(coordinator.pan)
        #expect(coordinator.panState.gestureRecognizer(coordinator.pan,
            shouldBeRequiredToFailBy: pager.panGestureRecognizer))
        coordinator.isOrganizing = false
        coordinator.configureOrganizingPan()
        #expect(!coordinator.panState.isEnabled)
        #expect(coordinator.holdDuration > organizingHold)
        coordinator.isOrganizing = true
        coordinator.pagesHorizontally = false
        coordinator.configureOrganizingPan()
        #expect(!coordinator.panState.isEnabled)
        #expect(coordinator.holdDuration == 0)
    }

    @Test func verticalAndDiagonalPullsLiftWhileMostlyHorizontalDragsPage() {
        for sign in [CGFloat(-1), CGFloat(1)] {
            #expect(MapEditablePostCardLiftGesture.Coordinator.prefersVerticalPickup(.init(x: 6, y: 12 * sign)))
            #expect(!MapEditablePostCardLiftGesture.Coordinator.prefersVerticalPickup(.init(x: 12 * sign, y: 6)))
        }
        #expect(!MapEditablePostCardLiftGesture.Coordinator.prefersVerticalPickup(.zero))
        #expect(MapEditablePostCardLiftGesture.Coordinator.prefersVerticalPickup(.init(x: 10, y: 10)))
        #expect(MapEditablePostCardLiftGesture.Coordinator.prefersVerticalPickup(.init(x: -11, y: -10)))
        #expect(!MapEditablePostCardLiftGesture.Coordinator.prefersVerticalPickup(.init(x: 15, y: 7)))
    }
}
#endif

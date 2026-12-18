#if DEBUG && targetEnvironment(simulator)
import CoreGraphics
import Testing
@testable import maptalk

@MainActor
struct MapNotebookOriginalMarkerGeometryTests {
    @Test
    func mapMarkerKeepsItsOriginalSizeAndPhotoOffset() {
        #expect(PostPlaceMapMarker.markerSize == CGSize(width: 58, height: 62))
        #expect(PostPlaceMapMarker.photoRect == CGRect(x: 9, y: 6, width: 40, height: 40))
    }
}
#endif

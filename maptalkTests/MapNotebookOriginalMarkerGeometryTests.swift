#if DEBUG && targetEnvironment(simulator)
import CoreGraphics
import Testing
@testable import maptalk

@MainActor
struct MapNotebookOriginalMarkerGeometryTests {
    @Test
    func mergeLandsOnTheFullPhotoAndKeepsTheFolderTileSeparate() {
        let tip = CGPoint(x: 200, y: 300)
        #expect(MapNotebookTile.width == 78 && MapNotebookTile.height == 80)
        #expect(PostPlaceMapMarker.markerSize == CGSize(width: 58, height: 62))
        #expect(PostPlaceMapMarker.photoRect(at: tip)
            == CGRect(x: 180, y: 244, width: 40, height: 40))
    }
}
#endif

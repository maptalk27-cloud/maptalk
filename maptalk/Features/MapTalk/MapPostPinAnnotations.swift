import CoreLocation
import MapKit
import SwiftUI

/// A compilation boundary for the homepage's unchanged Post-location markers.
struct MapPostPinAnnotations: MapContent {
    let coordinate: CLLocationCoordinate2D
    let isAllowed: Bool

    var body: some MapContent {
        Annotation("Dropped pin", coordinate: coordinate, anchor: .bottom) {
            Image(systemName: "mappin.circle.fill")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(isAllowed
                    ? Color(red: 0.13, green: 0.43, blue: 0.34) : .gray, .white)
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                .allowsHitTesting(false)
        }.annotationTitles(.hidden)
    }
}

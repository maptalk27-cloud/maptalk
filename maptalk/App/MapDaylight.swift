import Combine
import CoreLocation
import SwiftUI

extension EnvironmentValues {
    @Entry var mapDaylightScheme: ColorScheme? = nil
}

/// Read the existing device fix, never the map camera or a Post's location.
struct MapDaylight: ViewModifier {
    var enabled = true
    @Environment(\.appEnv) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var scheme: ColorScheme?

    func body(content: Content) -> some View {
        let resolved = enabled ? scheme : nil
        let active = enabled && phase == .active
        content
            .environment(\.mapDaylightScheme, resolved)
            .preferredColorScheme(resolved)
            .onReceive(environment.location.location.removeDuplicates { previous, next in
                guard let previous, let next else { return false }
                return next.distance(from: previous) < 5_000
            }) { location in
                if active { update(location) }
            }
            .task(id: active) {
                guard active else { return }
                while !Task.isCancelled {
                    update(environment.location.location.value)
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }

    private func update(_ location: CLLocation?) {
        let next = location.flatMap { Self.scheme(at: .now, coordinate: $0.coordinate) }
        if scheme != next { scheme = next }
    }

    // NOAA solar position, in UTC so time-zone and DST changes need no special cases.
    // https://gml.noaa.gov/grad/solcalc/solareqns.PDF
    static func scheme(at date: Date, coordinate: CLLocationCoordinate2D) -> ColorScheme? {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let year = utc.dateInterval(of: .year, for: date) else { return nil }
        let angle = 2 * Double.pi * (date.timeIntervalSince(year.start) - 43_200) / year.duration
        let correction = 229.18 * (0.000075 + 0.001868 * cos(angle) - 0.032077 * sin(angle)
            - 0.014615 * cos(2 * angle) - 0.040849 * sin(2 * angle))
        let declination = 0.006918 - 0.399912 * cos(angle) + 0.070257 * sin(angle)
            - 0.006758 * cos(2 * angle) + 0.000907 * sin(2 * angle)
            - 0.002697 * cos(3 * angle) + 0.00148 * sin(3 * angle)
        let minutes = date.timeIntervalSince(utc.startOfDay(for: date)) / 60
        let hour = ((minutes + correction) / 4 + coordinate.longitude - 180) * .pi / 180
        let latitude = coordinate.latitude * .pi / 180
        let sun = sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hour)
        return sun > cos(90.833 * .pi / 180) ? .light : .dark
    }
}

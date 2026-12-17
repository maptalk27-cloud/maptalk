#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Start the full app with isolated demo data and the Me tab selected.
enum MyMapLayoutComparisonPreview {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("--mymap-layout-comparison") ||
        Bundle.main.bundleIdentifier == "dev.mapflick.MyMapCompare"
    }

}
#endif

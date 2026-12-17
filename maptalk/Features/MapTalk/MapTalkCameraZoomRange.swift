import Foundation

/// Keep at most the newest dial target while the camera is busy. Relative pinch
/// movements compose instead of being lost; a new absolute dial target wins.
nonisolated internal enum MapTalkCameraZoomCommand: Equatable, Sendable {
    case absolute(CGFloat, animated: Bool, reportsValue: Bool = false)
    case relative(CGFloat)

    func appending(_ next: Self) -> Self {
        switch next {
        case .absolute: return next
        case let .relative(scale):
            switch self {
            case let .absolute(value, _, _): return .absolute(value * scale, animated: false, reportsValue: true)
            case let .relative(previous): return .relative(previous * scale)
            }
        }
    }
}

/// AVFoundation factors are relative to the active device's widest lens. The
/// display multiplier keeps a virtual camera's 0.5× / 1× labels familiar without
/// ever sending an unsupported factor to the device.
nonisolated internal struct MapTalkCameraZoomRange: Equatable, Sendable {
    let minimumFactor: CGFloat
    let maximumFactor: CGFloat
    let displayMultiplier: CGFloat

    init(minimumFactor: CGFloat, maximumFactor: CGFloat, displayMultiplier: CGFloat) {
        let lower = minimumFactor.isFinite ? max(1, minimumFactor) : 1
        let multiplier = displayMultiplier.isFinite && displayMultiplier > 0 ? displayMultiplier : 1
        let hardwareUpper = maximumFactor.isFinite ? max(lower, maximumFactor) : lower
        let displayLimit = 6 / multiplier
        self.minimumFactor = lower
        // The real hardware minimum wins if its range begins above our UI cap.
        self.maximumFactor = max(lower, min(hardwareUpper, displayLimit))
        self.displayMultiplier = multiplier
    }

    var defaultFactor: CGFloat { factor(forDisplay: 1) }

    /// Presets are display values; continuous pinch zoom can use the entire range.
    var presets: [CGFloat] {
        let lower = display(forFactor: minimumFactor)
        let upper = display(forFactor: maximumFactor)
        let supported: [CGFloat] = [0.5, 1, 2].filter { $0 >= lower && $0 <= upper }
        return supported.isEmpty ? [lower] : supported
    }

    func clamped(_ factor: CGFloat) -> CGFloat {
        guard !factor.isNaN else { return minimumFactor }
        return min(maximumFactor, max(minimumFactor, factor))
    }

    func factor(forDisplay value: CGFloat) -> CGFloat {
        clamped(value / displayMultiplier)
    }

    func display(forFactor factor: CGFloat) -> CGFloat {
        let value = clamped(factor) * displayMultiplier
        return value.isFinite ? value : .greatestFiniteMagnitude
    }

    static func label(forDisplay value: CGFloat) -> String {
        guard value.isFinite, value > 0 else { return "1×" }
        var label = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
        if label.hasSuffix(".0") { label.removeLast(2) }
        return label + "×"
    }
}

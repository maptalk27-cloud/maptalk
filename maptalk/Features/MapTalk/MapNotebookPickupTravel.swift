import CoreGraphics

/// Tiny movement should move the artwork before it can turn a tap into a drop.
/// Once a real drag begins, returning to the start must not reopen the item.
struct MapNotebookPickupTravel {
    static let dragDistance: CGFloat = 8
    private(set) var lifted = false
    private(set) var dragged = false

    /// Returns true once, when the preview should first appear.
    mutating func track(from origin: CGPoint, to point: CGPoint) -> Bool {
        let distance = hypot(point.x - origin.x, point.y - origin.y)
        if distance >= Self.dragDistance { dragged = true }
        guard !lifted, distance >= 3 else { return false }
        lifted = true
        return true
    }
}

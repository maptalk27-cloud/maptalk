import Foundation
import Testing
import UIKit
@testable import maptalk

struct MapTalkCameraZoomTests {
    @Test @MainActor
    func dialDragsContinuouslyAndReversesImmediatelyAtItsLimits() {
        let control = MapTalkCameraZoomDialControl(frame: CGRect(x: 0, y: 0, width: 360, height: 112))
        let range = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 128, displayMultiplier: 0.5)
        var requests: [(CGFloat, Bool)] = []
        control.configure(range: range, displayZoom: 1, enabled: true) { requests.append(($0, $1)) }
        #expect(control.beginPress(at: CGPoint(x: 180, y: 86)))
        #expect(control.continuePress(at: CGPoint(x: 70, y: 86)))
        #expect(control.isExpanded)
        #expect(control.displayedZoom > 1.8 && control.displayedZoom < 2.1)
        #expect(requests.last?.1 == false)
        // A delayed model frame must not pull the dial away from the finger.
        let duringDrag = control.displayedZoom
        control.configure(range: range, displayZoom: 1, enabled: true) { requests.append(($0, $1)) }
        #expect(control.displayedZoom == duringDrag)
        control.continuePress(at: CGPoint(x: -2_000, y: 86))
        #expect(control.displayedZoom == 6)
        control.continuePress(at: CGPoint(x: -1_990, y: 86))
        #expect(control.displayedZoom < 6)
        let released = control.displayedZoom
        let count = requests.count
        control.endPress(at: CGPoint(x: -1_990, y: 86))
        #expect(control.displayedZoom == released)
        #expect(requests.count == count, "Release must not snap, ramp or fire a preset")
        control.cancelInteraction()
    }

    @Test @MainActor
    func compactDialPassesEmptySpaceThroughAndKeepsPresetTaps() {
        let control = MapTalkCameraZoomDialControl(frame: CGRect(x: 0, y: 0, width: 360, height: 112))
        let range = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 128, displayMultiplier: 0.5)
        var requests: [(CGFloat, Bool)] = []
        control.configure(range: range, displayZoom: 1, enabled: true) { requests.append(($0, $1)) }
        #expect(!control.point(inside: CGPoint(x: 180, y: 15), with: nil))
        #expect(control.point(inside: CGPoint(x: 226, y: 86), with: nil))
        #expect(control.beginPress(at: CGPoint(x: 226, y: 86)))
        control.endPress(at: CGPoint(x: 226, y: 86))
        #expect(requests.count == 1)
        #expect(requests.first?.0 == 2)
        #expect(requests.first?.1 == true)
        control.configure(range: range, displayZoom: 3.2, enabled: true) { _, _ in }
        #expect(control.point(inside: CGPoint(x: 180, y: 51), with: nil))
        #expect(control.beginPress(at: CGPoint(x: 180, y: 51)))
        control.endPress(at: CGPoint(x: 180, y: 51))
        #expect(control.isExpanded, "The free-zoom readout should reopen its dial")
        control.configure(range: range, displayZoom: 2, enabled: false) { _, _ in }
        #expect(!control.point(inside: CGPoint(x: 226, y: 86), with: nil))
        #expect(!control.beginPress(at: CGPoint(x: 226, y: 86)))
    }

    @Test @MainActor
    func renderDialForVisualReview() throws {
        let control = MapTalkCameraZoomDialControl(frame: CGRect(x: 0, y: 0, width: 360, height: 112))
        let range = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 128, displayMultiplier: 0.5)
        let preview = UIGraphicsImageRenderer(size: CGSize(width: 390, height: 270)).image { output in
            UIColor(white: 0.24, alpha: 1).setFill()
            output.fill(CGRect(x: 0, y: 0, width: 390, height: 270))
            for (index, expanded) in [false, true].enumerated() {
                control.configure(range: range, displayZoom: expanded ? 3.2 : 1, enabled: true) { _, _ in }
                control.setExpanded(expanded)
                control.layoutIfNeeded()
                control.layer.displayIfNeeded()
                output.cgContext.saveGState()
                output.cgContext.translateBy(x: 15, y: CGFloat(index) * 130 + 10)
                control.layer.render(in: output.cgContext)
                output.cgContext.restoreGState()
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mapflick-zoom-dial-preview.png")
        try #require(preview.pngData()).write(to: url)
        print("ZOOM_DIAL_PREVIEW \(url.path)")
        control.cancelInteraction()
    }

    @Test
    func dialMovesReplacePendingTargetsInsteadOfPlayingABacklog() {
        var pending = MapTalkCameraZoomCommand.absolute(1, animated: false)
        for step in 2...40 {
            pending = pending.appending(.absolute(CGFloat(step) / 10, animated: false))
        }
        #expect(pending == .absolute(4, animated: false))
        #expect(pending.appending(.absolute(2, animated: true)) == .absolute(2, animated: true))
    }

    @Test
    func coalescedPinchKeepsAllMovementAndDialTargetTakesPriority() {
        let pinch = MapTalkCameraZoomCommand.relative(2).appending(.relative(1.5))
        #expect(pinch == .relative(3))
        #expect(pinch.appending(.absolute(4, animated: false)) == .absolute(4, animated: false))
        #expect(MapTalkCameraZoomCommand.absolute(4, animated: true).appending(.relative(0.5))
            == .absolute(2, animated: false, reportsValue: true))
    }

    @Test
    func virtualUltraWideUsesFamiliarLabelsAndStopsAtSixTimes() {
        let zoom = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 128, displayMultiplier: 0.5)
        #expect(zoom.minimumFactor == 1)
        #expect(zoom.maximumFactor == 12)
        #expect(zoom.defaultFactor == 2)
        #expect(zoom.presets == [0.5, 1, 2])
        #expect(zoom.factor(forDisplay: 0.5) == 1)
        #expect(zoom.factor(forDisplay: 2) == 4)
        #expect(zoom.display(forFactor: 128) == 6)
    }

    @Test
    func frontAndSingleLensCamerasDoNotOfferUnsupportedHalfTimes() {
        let zoom = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 8, displayMultiplier: 1)
        #expect(zoom.maximumFactor == 6)
        #expect(zoom.defaultFactor == 1)
        #expect(zoom.presets == [1, 2])
        #expect(zoom.factor(forDisplay: 0.5) == 1)
        #expect(zoom.display(forFactor: 2) == 2)
    }

    @Test
    func narrowRangeFiltersUnavailablePresetsAndFallsBackToActualMinimum() {
        let narrow = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 1.5, displayMultiplier: 1)
        #expect(narrow.presets == [1])
        let cropped = MapTalkCameraZoomRange(minimumFactor: 3, maximumFactor: 4, displayMultiplier: 1)
        #expect(cropped.presets == [3])
        #expect(cropped.defaultFactor == 3)
        let fixed = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 1, displayMultiplier: 0.5)
        #expect(fixed.presets == [0.5])
        #expect(fixed.defaultFactor == 1)
    }

    @Test
    func malformedBoundsAlwaysLeaveASafeFiniteHardwareRange() {
        let invalid = MapTalkCameraZoomRange(minimumFactor: .nan, maximumFactor: .infinity, displayMultiplier: .nan)
        #expect(invalid.minimumFactor == 1)
        #expect(invalid.maximumFactor == 1)
        #expect(invalid.displayMultiplier == 1)
        #expect(invalid.defaultFactor == 1)
        #expect(invalid.presets == [1])

        let reversed = MapTalkCameraZoomRange(minimumFactor: 3, maximumFactor: 2, displayMultiplier: 0)
        #expect(reversed.minimumFactor == 3)
        #expect(reversed.maximumFactor == 3)
        #expect(reversed.displayMultiplier == 1)

        let negative = MapTalkCameraZoomRange(minimumFactor: -2, maximumFactor: -1, displayMultiplier: -0.5)
        #expect(negative.minimumFactor == 1)
        #expect(negative.maximumFactor == 1)
        #expect(negative.displayMultiplier == 1)
    }

    @Test
    func gestureRequestsClampBeforeReachingHardware() {
        let zoom = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 10, displayMultiplier: 0.5)
        #expect(zoom.clamped(-5) == 1)
        #expect(zoom.clamped(5) == 5)
        #expect(zoom.clamped(999) == 10)
        #expect(zoom.clamped(.nan) == 1)
        #expect(zoom.clamped(.infinity) == 10)
        #expect(zoom.clamped(-.infinity) == 1)
        #expect(zoom.factor(forDisplay: .nan) == 1)
        #expect(zoom.factor(forDisplay: .infinity) == 10)
        #expect(zoom.display(forFactor: .nan) == 0.5)
    }

    @Test
    func hardwareMinimumIsNeverViolatedEvenAboveTheDisplayCap() {
        let zoom = MapTalkCameraZoomRange(minimumFactor: 8, maximumFactor: 16, displayMultiplier: 1)
        #expect(zoom.minimumFactor == 8)
        #expect(zoom.maximumFactor == 8)
        #expect(zoom.defaultFactor == 8)
        #expect(zoom.presets == [8])
    }

    @Test
    func displayedLabelsStayShortAndConsistent() {
        #expect(MapTalkCameraZoomRange.label(forDisplay: 0.5) == "0.5×")
        #expect(MapTalkCameraZoomRange.label(forDisplay: 1) == "1×")
        #expect(MapTalkCameraZoomRange.label(forDisplay: 1.26) == "1.3×")
        #expect(MapTalkCameraZoomRange.label(forDisplay: 2.01) == "2×")
        #expect(MapTalkCameraZoomRange.label(forDisplay: 6) == "6×")
        #expect(MapTalkCameraZoomRange.label(forDisplay: .nan) == "1×")
        #expect(MapTalkCameraZoomRange.label(forDisplay: .infinity) == "1×")
    }
}

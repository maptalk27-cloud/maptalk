import SwiftUI
import UIKit

/// The dial reserves its space up front. Expanding the ruler never moves the
/// shutter, and the transparent area above the compact presets passes touches
/// through to the camera preview.
@MainActor
internal struct MapTalkCameraZoomDial: UIViewRepresentable {
    let range: MapTalkCameraZoomRange
    let displayZoom: CGFloat
    let isEnabled: Bool
    /// Absolute, displayed zoom (not AVFoundation's raw device factor).
    /// Only preset taps request an animated camera ramp.
    let onChange: (CGFloat, Bool) -> Void

    func makeUIView(context: Context) -> MapTalkCameraZoomDialControl {
        MapTalkCameraZoomDialControl()
    }

    func updateUIView(_ view: MapTalkCameraZoomDialControl, context: Context) {
        view.configure(range: range, displayZoom: displayZoom, enabled: isEnabled, onChange: onChange)
    }

    static func dismantleUIView(_ view: MapTalkCameraZoomDialControl, coordinator: ()) {
        view.cancelInteraction()
    }
}

@MainActor
internal final class MapTalkCameraZoomDialControl: UIControl {
    private var range = MapTalkCameraZoomRange(minimumFactor: 1, maximumFactor: 1, displayMultiplier: 1)
    private var currentZoom: CGFloat = 1
    private var onChange: ((CGFloat, Bool) -> Void)?
    private var expanded = false
    private var touchActive = false
    private var dragging = false
    private var touchStart = CGPoint.zero
    private var lastTouchX: CGFloat = 0
    private var initialPreset: Int?
    private var holdTimer: Timer?
    private var collapseTimer: Timer?
    private let angularScale: CGFloat = 0.65

    var isExpanded: Bool { expanded }
    var displayedZoom: CGFloat { currentZoom }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityIdentifier = "maptalk.place.zoom-dial"
        accessibilityLabel = "Camera zoom"
        accessibilityHint = "Swipe up or down to adjust. Drag the dial left or right for continuous zoom."
        accessibilityTraits = [.adjustable]
    }

    required init?(coder: NSCoder) { nil }

    func configure(range: MapTalkCameraZoomRange, displayZoom: CGFloat, enabled: Bool,
                   onChange: @escaping (CGFloat, Bool) -> Void) {
        let rangeChanged = self.range != range
        if rangeChanged { cancelInteraction() }
        self.range = range
        self.onChange = onChange
        isEnabled = enabled && range.maximumFactor > range.minimumFactor
        if !isEnabled { cancelInteraction() }
        // The hardware/model may still report the preceding frame while the
        // finger moves. The current touch owns the displayed value until release.
        if !touchActive {
            currentZoom = range.display(forFactor: range.factor(forDisplay: displayZoom))
        }
        updateAccessibility()
        setNeedsDisplay()
    }

    private var presetRow: CGRect {
        let width = CGFloat(range.presets.count) * 46 + 8
        return CGRect(x: (bounds.width - width) / 2, y: max(0, bounds.height - 48), width: width, height: 44)
    }

    private func presetRect(at index: Int) -> CGRect {
        CGRect(x: presetRow.minX + 4 + CGFloat(index) * 46, y: presetRow.minY, width: 46, height: 44)
    }

    private func presetIndex(at point: CGPoint) -> Int? {
        range.presets.indices.first { presetRect(at: $0).contains(point) }
    }

    private var showsFreeZoom: Bool {
        !range.presets.contains { abs(currentZoom - $0) < 0.06 }
    }

    private var currentValueRect: CGRect {
        CGRect(x: bounds.midX - 30, y: presetRow.minY - 28, width: 60, height: 28)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        return expanded ? bounds.contains(point)
            : presetRow.contains(point) || (showsFreeZoom && currentValueRect.contains(point))
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        beginPress(at: touch.location(in: self))
    }

    @discardableResult
    func beginPress(at point: CGPoint) -> Bool {
        guard isEnabled, !touchActive, point.x.isFinite, point.y.isFinite,
              bounds.width > 0, bounds.height > 0,
              self.point(inside: point, with: nil) else { return false }
        collapseTimer?.invalidate()
        collapseTimer = nil
        touchActive = true
        dragging = expanded
        touchStart = point
        lastTouchX = point.x
        initialPreset = expanded ? nil : presetIndex(at: point)
        let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.touchActive else { return }
                self.dragging = true
                self.setExpanded(true)
            }
        }
        holdTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        continuePress(at: touch.location(in: self))
    }

    @discardableResult
    func continuePress(at point: CGPoint) -> Bool {
        guard touchActive else { return false }
        guard point.x.isFinite, point.y.isFinite else { return true }
        let distance = point.x - touchStart.x
        if !dragging, abs(distance) >= 4 {
            dragging = true
            holdTimer?.invalidate()
            holdTimer = nil
            setExpanded(true)
        }
        if dragging {
            // Marks move with the finger beneath a stationary center pointer.
            // Rebase at every event, including at a hardware limit, so reversing
            // direction never requires dragging back through dead travel.
            let delta = point.x - lastTouchX
            lastTouchX = point.x
            let exponent = max(-12, min(12, -delta / pointsPerLogUnit))
            setZoom(currentZoom * exp(exponent), animated: false)
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        endPress(at: touch?.location(in: self))
        super.endTracking(touch, with: event)
    }

    func endPress(at point: CGPoint?) {
        guard touchActive else { return }
        holdTimer?.invalidate()
        holdTimer = nil
        if !dragging, let index = initialPreset, let point,
           presetRect(at: index).insetBy(dx: -8, dy: -12).contains(point) {
            setZoom(range.presets[index], animated: true)
        } else if !dragging, showsFreeZoom, let point, currentValueRect.contains(point) {
            setExpanded(true)
        }
        touchActive = false
        dragging = false
        initialPreset = nil
        scheduleCollapse()
    }

    override func cancelTracking(with event: UIEvent?) {
        holdTimer?.invalidate()
        holdTimer = nil
        touchActive = false
        dragging = false
        initialPreset = nil
        scheduleCollapse()
        super.cancelTracking(with: event)
    }

    func cancelInteraction() {
        holdTimer?.invalidate()
        collapseTimer?.invalidate()
        holdTimer = nil
        collapseTimer = nil
        touchActive = false
        dragging = false
        initialPreset = nil
        expanded = false
        setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelInteraction() }
    }

    private var radius: CGFloat { max(180, min(270, bounds.width * 0.72)) }
    private var pointsPerLogUnit: CGFloat { radius * angularScale }

    private func setZoom(_ value: CGFloat, animated: Bool) {
        let next = range.display(forFactor: range.factor(forDisplay: value))
        guard next.isFinite, next > 0 else { return }
        let changed = abs(next - currentZoom) > 0.0001
        currentZoom = next
        updateAccessibility()
        setNeedsDisplay()
        if changed { onChange?(next, animated) }
    }

    func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        expanded = value
        if window != nil, !UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            layer.add(fade, forKey: "zoom-dial-visibility")
        }
        setNeedsDisplay()
    }

    private func scheduleCollapse() {
        collapseTimer?.invalidate()
        guard expanded else { return }
        let timer = Timer(timeInterval: 0.75, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.touchActive else { return }
                self.collapseTimer = nil
                self.setExpanded(false)
            }
        }
        collapseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateAccessibility() {
        accessibilityValue = MapTalkCameraZoomRange.label(forDisplay: currentZoom)
        accessibilityTraits = isEnabled ? [.adjustable] : [.adjustable, .notEnabled]
    }

    override func accessibilityIncrement() { adjustForAccessibility(0.1) }
    override func accessibilityDecrement() { adjustForAccessibility(-0.1) }

    private func adjustForAccessibility(_ change: CGFloat) {
        guard isEnabled else { return }
        setExpanded(true)
        setZoom(currentZoom + change, animated: false)
        scheduleCollapse()
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0, let context = UIGraphicsGetCurrentContext() else { return }
        context.setAlpha(isEnabled ? 1 : 0.45)
        if expanded { drawRuler(in: context) }
        else { drawPresets() }
    }

    private func drawPresets() {
        UIColor.black.withAlphaComponent(0.42).setFill()
        UIBezierPath(roundedRect: presetRow, cornerRadius: 22).fill()
        for (index, preset) in range.presets.enumerated() {
            let selected = abs(currentZoom - preset) < 0.06
            let rect = presetRect(at: index)
            if selected {
                UIColor.white.withAlphaComponent(0.12).setFill()
                UIBezierPath(ovalIn: rect.insetBy(dx: 5, dy: 4)).fill()
            }
            drawText(MapTalkCameraZoomRange.label(forDisplay: preset), center: CGPoint(x: rect.midX, y: rect.midY),
                     font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                     color: selected ? .systemYellow : .white)
        }
        // Keep the real value discoverable after a free drag, without replacing
        // a preset's label with a different action or adding another button.
        if showsFreeZoom {
            drawText(MapTalkCameraZoomRange.label(forDisplay: currentZoom),
                     center: CGPoint(x: bounds.midX, y: presetRow.minY - 13),
                     font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), color: .systemYellow)
        }
    }

    private func drawRuler(in context: CGContext) {
        let center = CGPoint(x: bounds.midX, y: radius + 29)
        let arc = UIBezierPath()
        arc.addArc(withCenter: center, radius: radius, startAngle: -.pi, endAngle: 0, clockwise: true)
        arc.addLine(to: CGPoint(x: center.x + radius, y: bounds.maxY))
        arc.addLine(to: CGPoint(x: center.x - radius, y: bounds.maxY))
        arc.close()
        UIColor.black.withAlphaComponent(0.52).setFill()
        arc.fill()

        let lower = range.display(forFactor: range.minimumFactor)
        let upper = range.display(forFactor: range.maximumFactor)
        let majorMarks: [CGFloat] = [0.5, 1, 2, 3, 4, 5, 6]
        for step in 5...60 {
            let value = CGFloat(step) / 10
            guard value >= lower, value <= upper else { continue }
            let isMajor = majorMarks.contains(value)
            let angle = -.pi / 2 + log(value / currentZoom) * angularScale
            let outer = point(center: center, radius: radius - 8, angle: angle)
            guard outer.x >= 12, outer.x <= bounds.width - 12, outer.y < bounds.height - 24 else { continue }
            let inner = point(center: center, radius: radius - (isMajor ? 23 : 15), angle: angle)
            context.setStrokeColor(UIColor.white.withAlphaComponent(isMajor ? 0.95 : 0.45).cgColor)
            context.setLineWidth(isMajor ? 1.5 : 1)
            context.move(to: outer)
            context.addLine(to: inner)
            context.strokePath()
            if isMajor {
                let labelCenter = point(center: center, radius: radius - 37, angle: angle)
                if labelCenter.y < bounds.height - 28 {
                    drawText(MapTalkCameraZoomRange.label(forDisplay: value).replacingOccurrences(of: "×", with: ""),
                             center: labelCenter, font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                             color: .white.withAlphaComponent(0.9))
                }
            }
        }

        context.setStrokeColor(UIColor.systemYellow.cgColor)
        context.setLineWidth(2.5)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: bounds.midX, y: 20))
        context.addLine(to: CGPoint(x: bounds.midX, y: 38))
        context.strokePath()
        drawText(MapTalkCameraZoomRange.label(forDisplay: currentZoom),
                 center: CGPoint(x: bounds.midX, y: bounds.height - 15),
                 font: .monospacedDigitSystemFont(ofSize: 17, weight: .semibold), color: .systemYellow)
    }

    private func point(center: CGPoint, radius: CGFloat, angle: CGFloat) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }

    private func drawText(_ text: String, center: CGPoint, font: UIFont, color: UIColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2),
                               withAttributes: attributes)
    }
}

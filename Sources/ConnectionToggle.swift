import AppKit

/// Fixed reference geometry in points, shared by the toolbar and menu.
/// NSSwitch's intrinsic size changes with Tahoe toolbar context and can draw
/// outside a SwiftUI .frame. Keep NSButton's keyboard/action/accessibility
/// behavior, but draw the track inside our own explicit bounds.
final class ConnectionToggle: NSButton {
    static let referenceSize = NSSize(width: 54, height: 24)
    let trackSize: NSSize
    override var intrinsicContentSize: NSSize { trackSize }

    init(size: NSSize = ConnectionToggle.referenceSize) {
        self.trackSize = size
        super.init(frame: NSRect(origin: .zero, size: size))
        setButtonType(.switch)
        title = ""
        isBordered = false
        focusRingType = .exterior
        setAccessibilityLabel("Tailscale connection")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let w = trackSize.width
        let h = trackSize.height
        let radius = h / 2
        let inset: CGFloat = 2
        let track = NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        let on = state == .on
        let trackColor = on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor.withAlphaComponent(0.32)
        trackColor.withAlphaComponent(isEnabled ? (on ? 1 : 0.32) : 0.18).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        let thumbH = h - inset * 2
        let thumbW = max(thumbH, round(w * 0.58))
        let thumbX = on ? (track.maxX - inset - thumbW) : (track.minX + inset)
        let thumb = NSRect(x: thumbX, y: track.minY + inset, width: thumbW, height: thumbH)
        NSColor(white: isHighlighted ? 0.86 : 0.96, alpha: isEnabled ? 1 : 0.65).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: thumbH / 2, yRadius: thumbH / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let radius = trackSize.height / 2
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

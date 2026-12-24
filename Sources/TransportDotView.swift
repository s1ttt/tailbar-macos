import AppKit

/// A single colored dot within the status item's 3×3 glyph. The glyph stays a
/// template image so it follows the menu bar's appearance; this transparent,
/// non-interactive view colors only the top-left dot with the built-in Xray
/// state, independent of Tailscale.
final class TransportDotView: NSView {
    var xrayState: XrayState = .disabled {
        didSet {
            isHidden = Self.dotColor(for: xrayState) == nil
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Built-in Xray dot color: green running, orange starting, red failed,
    /// hidden (nil) when Xray is disabled.
    static func dotColor(for state: XrayState) -> NSColor? {
        switch state {
        case .running: return NSColor.systemGreen
        case .starting: return NSColor.systemOrange
        case .failed: return NSColor.systemRed
        case .disabled: return nil
        }
    }

    static func topLeftDotCenter(in imageRect: NSRect) -> NSPoint {
        // TailbarGlyph's 18×18 canvas puts the top-left centre at 3.0 / 15.0.
        let fraction: CGFloat = 3.0 / 18.0
        return NSPoint(x: imageRect.minX + imageRect.width * fraction,
                       y: imageRect.maxY - imageRect.height * fraction)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let color = Self.dotColor(for: xrayState) else { return }

        let button = superview as? NSButton
        let imageRect = button?.cell?.imageRect(forBounds: button?.bounds ?? bounds)
            ?? NSRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
        let center = Self.topLeftDotCenter(in: imageRect)
        let radius = imageRect.width * 2.05 / 18.0
        let dot = NSRect(x: center.x - radius, y: center.y - radius,
                         width: radius * 2, height: radius * 2)
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}

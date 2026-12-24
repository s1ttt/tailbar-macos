import AppKit

final class MenuConnectionHeader: NSView {
    static let toggleSize = NSSize(width: 38, height: 20)
    private let onToggle: () -> Void
    private let titleLabel: NSTextField
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var hoverArea: NSTrackingArea?
    private var highlighted = false
    private var enabled: Bool
    init(title: String = "Tailbar",
         state: String,
         connected: Bool,
         enabled: Bool,
         onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        self.enabled = enabled
        self.titleLabel = NSTextField(labelWithString: title)
        super.init(frame: NSRect(x: 0, y: 0, width: 288, height: 34))
        autoresizingMask = [.width]
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.frame = NSRect(x: 14, y: 17, width: 212, height: 15)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.autoresizingMask = [.width]
        subtitleLabel.stringValue = state
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.frame = NSRect(x: 14, y: 3, width: 212, height: 14)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.autoresizingMask = [.width]
        let toggle = ConnectionToggle(size: Self.toggleSize)
        toggle.frame = NSRect(x: 236, y: 7, width: Self.toggleSize.width, height: Self.toggleSize.height)
        toggle.state = connected ? .on : .off
        toggle.isEnabled = enabled
        toggle.setAccessibilityLabel("\(title) connection")
        toggle.target = self
        toggle.action = #selector(change)
        toggle.autoresizingMask = [.minXMargin]
        addSubview(titleLabel); addSubview(subtitleLabel); addSubview(toggle)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title == "Tailbar" ? "Tailbar: Tailscale \(state)" : "\(title): \(state)")
        setAccessibilityEnabled(enabled)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var titleValue: String { titleLabel.stringValue }
    var subtitleValue: String { subtitleLabel.stringValue }
    var isMenuHighlighted: Bool { highlighted }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { setMenuHighlighted(true) }
    override func mouseExited(with event: NSEvent) { setMenuHighlighted(false) }
    func setMenuHighlighted(_ value: Bool) {
        highlighted = value && enabled
        titleLabel.textColor = highlighted ? .selectedMenuItemTextColor : .labelColor
        subtitleLabel.textColor = highlighted ? .selectedMenuItemTextColor : .secondaryLabelColor
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 6, yRadius: 6).fill()
        }
    }
    override func mouseUp(with event: NSEvent) { if enabled { onToggle() } }
    override func accessibilityPerformPress() -> Bool { guard enabled else { return false }; onToggle(); return true }
    @objc private func change() { if enabled { onToggle() } }
}

/// Renders a real 2× bitmap circular avatar so macOS 15/26 NSMenu renders it
/// consistently beside the account title and subtitle (matching native Tailscale).
func makeAccountAvatarImage(for name: String) -> NSImage {
    let side = 30
    let px = side * 2
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return NSImage(size: NSSize(width: side, height: side))
    }
    rep.size = NSSize(width: side, height: side)
    NSGraphicsContext.saveGraphicsState()
    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
        NSGraphicsContext.current = ctx
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        NSColor(calibratedWhite: 0.16, alpha: 0.92).setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
        let initial = name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "T"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85)
        ]
        let size = (initial as NSString).size(withAttributes: attrs)
        (initial as NSString).draw(
            at: NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2),
            withAttributes: attrs
        )
    }
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: side, height: side))
    image.addRepresentation(rep)
    image.isTemplate = false
    return image
}

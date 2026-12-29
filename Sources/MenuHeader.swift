import AppKit

final class MenuConnectionHeader: NSView {
    static let toggleSize = NSSize(width: 38, height: 20)
    private var onToggle: () -> Void
    private let titleLabel: NSTextField
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let toggle: ConnectionToggle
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
        self.toggle = ConnectionToggle(size: Self.toggleSize)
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

    /// Updates subtitle, toggle state, enabled flag and action in place while the
    /// parent NSMenu is open (without removing or recreating NSMenuItem objects).
    func update(state: String, connected: Bool, enabled: Bool, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        self.enabled = enabled
        subtitleLabel.stringValue = state
        toggle.state = connected ? .on : .off
        toggle.isEnabled = enabled
        if !enabled && highlighted {
            setMenuHighlighted(false)
        }
        let title = titleLabel.stringValue
        setAccessibilityLabel(title == "Tailbar" ? "Tailbar: Tailscale \(state)" : "\(title): \(state)")
        setAccessibilityEnabled(enabled)
        needsDisplay = true
    }

    var titleValue: String { titleLabel.stringValue }
    var subtitleValue: String { subtitleLabel.stringValue }
    var toggleOn: Bool { toggle.state == .on }
    var isHeaderEnabled: Bool { enabled }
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

/// Renders a real 2× Retina circular avatar backed by a CGImage so macOS 15–27
/// NSMenu renders it consistently beside a 2-line attributedTitle (matching
/// native Tailscale). Uses `photo` when available, otherwise a dark circular
/// monogram fallback.
func makeAccountAvatarImage(for name: String, photo: NSImage? = nil) -> NSImage {
    let side: CGFloat = 30
    let scale: CGFloat = 2
    let px = Int(side * scale)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let cgCtx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return NSImage(size: NSSize(width: side, height: side))
    }

    cgCtx.scaleBy(x: scale, y: scale)
    let rect = CGRect(x: 0, y: 0, width: side, height: side)
    let circleRect = rect.insetBy(dx: 1, dy: 1)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: cgCtx, flipped: false)
    NSGraphicsContext.current = nsCtx

    NSBezierPath(ovalIn: circleRect).addClip()
    NSColor(calibratedWhite: 0.16, alpha: 0.92).setFill()
    NSBezierPath(ovalIn: circleRect).fill()

    if let photo, photo.size.width > 0, photo.size.height > 0 {
        let imgAspect = photo.size.width / photo.size.height
        var drawRect = circleRect
        if imgAspect > 1 {
            let scaledW = circleRect.height * imgAspect
            drawRect = NSRect(x: circleRect.midX - scaledW / 2, y: circleRect.minY, width: scaledW, height: circleRect.height)
        } else {
            let scaledH = circleRect.width / imgAspect
            drawRect = NSRect(x: circleRect.minX, y: circleRect.midY - scaledH / 2, width: circleRect.width, height: scaledH)
        }
        photo.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    } else {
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

    guard let cgImage = cgCtx.makeImage() else {
        return NSImage(size: NSSize(width: side, height: side))
    }
    let image = NSImage(cgImage: cgImage, size: NSSize(width: side, height: side))
    image.isTemplate = false
    return image
}

/// Builds the 2-line attributedTitle for the account menu item so macOS 26/27
/// Liquid Glass NSMenu keeps `item.image` visible alongside the native `>`
/// submenu chevron (setting `NSMenuItem.subtitle` suppresses `item.image` on
/// macOS 26+ SDKs).
func makeAccountMenuAttributedTitle(primary: String, secondary: String) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 1
    let result = NSMutableAttributedString(
        string: primary,
        attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
    )
    if !secondary.isEmpty {
        result.append(NSAttributedString(
            string: "\n" + secondary,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ]
        ))
    }
    return result
}

/// In-memory cache for Tailscale account `ProfilePicURL` avatars.
final class AccountAvatarCache {
    static let shared = AccountAvatarCache()
    private var photos: [String: NSImage] = [:]
    private var inFlight: Set<String> = []

    func cachedPhoto(for urlString: String?) -> NSImage? {
        guard let urlString, !urlString.isEmpty else { return nil }
        return photos[urlString]
    }

    func fetchIfNeeded(urlString: String?, onLoaded: @escaping () -> Void) {
        guard let urlString, !urlString.isEmpty,
              photos[urlString] == nil,
              !inFlight.contains(urlString),
              let url = URL(string: urlString),
              url.scheme == "https" else { return }
        inFlight.insert(urlString)
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let image = data.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight.remove(urlString)
                if let image {
                    self.photos[urlString] = image
                    onLoaded()
                }
            }
        }.resume()
    }
}

struct QuickExitNodeResolution: Equatable {
    let targetIP: String
    let name: String
    let active: Bool
    let online: Bool
}

/// Picks the Exit Node bound to the menu bar quick toggle:
/// 1. Currently active exit node (always shown as ON so the toggle never desyncs).
/// 2. Last user-selected exit node from the `Exit Nodes` submenu (persisted).
/// 3. First online exit node, or first available exit node.
/// Returns `nil` when the tailnet has no exit nodes at all (hides the toggle row).
func resolveQuickExitNode(status: TSStatus?, preferredTarget: String?) -> QuickExitNodeResolution? {
    let allPeers: [TSPeer] = status?.peer.map { Array($0.values) } ?? []
    let candidates = allPeers
        .filter { $0.ExitNodeOption == true }
        .sorted {
            displayName(dnsName: $0.DNSName, fallback: $0.HostName ?? "") <
            displayName(dnsName: $1.DNSName, fallback: $1.HostName ?? "")
        }

    if let activeID = status?.exitNodeStatus?.ID, !activeID.isEmpty {
        let activePeer = allPeers.first { $0.ID == activeID }
        let name = activePeer.map { displayName(dnsName: $0.DNSName, fallback: $0.HostName ?? "Exit Node") } ?? "Exit Node"
        let ip = activePeer?.TailscaleIPs?.first ?? ""
        let online = status?.exitNodeStatus?.Online ?? activePeer?.Online ?? true
        return QuickExitNodeResolution(targetIP: ip, name: name, active: true, online: online)
    }

    guard !candidates.isEmpty else { return nil }

    let chosen: TSPeer
    if let preferredTarget, !preferredTarget.isEmpty,
       let match = candidates.first(where: { $0.TailscaleIPs?.first == preferredTarget }) {
        chosen = match
    } else if let onlinePeer = candidates.first(where: { $0.Online == true }) {
        chosen = onlinePeer
    } else {
        chosen = candidates[0]
    }

    let name = displayName(dnsName: chosen.DNSName, fallback: chosen.HostName ?? "Exit Node")
    let ip = chosen.TailscaleIPs?.first ?? ""
    return QuickExitNodeResolution(targetIP: ip, name: name, active: false, online: chosen.Online ?? false)
}

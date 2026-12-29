import AppKit
import Foundation
import ServiceManagement
import UserNotifications

let tailscaleBin = "/opt/homebrew/opt/tailscale/bin/tailscale"
let tailscaleSocket = "/var/run/tailscaled.socket"

// MARK: - status --json model

struct TSSelf: Decodable {
    let UserID: Int64?
    let TailscaleIPs: [String]?
    let DNSName: String?
    let Online: Bool?
}

struct TSPeer: Decodable {
    let UserID: Int64?
    let ID: String?
    let HostName: String?
    let DNSName: String?
    let TailscaleIPs: [String]?
    let Online: Bool?
    let LastSeen: String?
    let Relay: String?
    let ExitNodeOption: Bool?
    let OS: String?
    let Tags: [String]?
    let RxBytes: Int64?
    let TxBytes: Int64?
}

struct TSExitNodeStatus: Decodable {
    let ID: String?
    let Online: Bool?
}

/// Tailbar's own status glyph, drawn in code: a 3×3 dot grid whose lit dots
/// form the classic Tailscale "T" (middle row plus bottom-centre dot).
/// Indices are row-major with row 0 at the top.
enum TailbarGlyph {
    static let connected: Set<Int> = [3, 4, 5, 7]
    /// Health warning: the centre of the bar is drawn as a ring.
    static let warningSpot = 4
    /// 16-frame crisp binary dot-matrix connecting animation (every dot is
    /// strictly bright or dim, matching Tailscale's macOS connecting cadence).
    static let connectingFrames: [Set<Int>] = [
        [1, 2, 3, 5],
        [1, 2, 5, 7],
        [1, 2],
        [2, 4],
        [1],
        [5],
        [4],
        [2],
        [6],
        [6, 7],
        [3, 6, 7],
        [3, 4, 7],
        [3, 4, 5, 7],
        [3, 4, 5],
        [1, 4, 5, 6],
        [1, 2, 4, 5]
    ]
    static var frameCount: Int { connectingFrames.count }
    static let animationInterval: TimeInterval = 0.14
    static let buildOrder = [3, 4, 5, 7]

    /// Sleek rounded-stroke Exit Node arrow (`→`) spanning bottom-centre to
    /// bottom-right of the 18×18 canvas. Stroked first with `clear` at
    /// `exitArrowKnockoutWidth` to carve a crisp halo (including the subtle
    /// notch in the middle-right dot), then stroked solid at
    /// `exitArrowStrokeWidth` — matching official Tailscale's geometry.
    static let exitArrowKnockoutWidth: CGFloat = 4.2
    static let exitArrowStrokeWidth: CGFloat = 1.9

    static func exitArrowPath() -> NSBezierPath {
        let path = NSBezierPath()
        // Horizontal shaft
        path.move(to: NSPoint(x: 7.6, y: 4.1))
        path.line(to: NSPoint(x: 15.9, y: 4.1))
        // 45° chevron arrowhead
        path.move(to: NSPoint(x: 13.0, y: 7.0))
        path.line(to: NSPoint(x: 15.9, y: 4.1))
        path.line(to: NSPoint(x: 13.0, y: 1.2))
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    /// Crisp binary per-dot opacity for the 16-frame connecting animation.
    static func connectingAlpha(for index: Int, frame: Int) -> CGFloat {
        connectingFrame(frame).contains(index) ? 1.0 : 0.35
    }

    static func connectingFrame(_ frame: Int) -> Set<Int> {
        let step = ((frame % frameCount) + frameCount) % frameCount
        return connectingFrames[step]
    }
}

struct TSTailnet: Decodable {
    let Name: String?
}

struct TSStatus: Decodable {
    var backendState: String?
    let version: String?
    let selfNode: TSSelf?
    let peer: [String: TSPeer]?
    let exitNodeStatus: TSExitNodeStatus?
    let currentTailnet: TSTailnet?
    let user: [String: TSUser]?
    let health: [String]?
    let authURL: String?

    enum CodingKeys: String, CodingKey {
        case backendState = "BackendState"
        case version = "Version"
        case selfNode = "Self"
        case peer = "Peer"
        case exitNodeStatus = "ExitNodeStatus"
        case currentTailnet = "CurrentTailnet"
        case user = "User"
        case health = "Health"
        case authURL = "AuthURL"
    }
}

struct TSUser: Decodable {
    let LoginName: String?
    let DisplayName: String?
    let ProfilePicURL: String?
}

// MARK: - debug prefs model (undocumented but stable enough for local UI state)

struct TSPrefs: Decodable {
    let ExitNodeID: String?
    let ExitNodeAllowLANAccess: Bool?
    let AdvertiseRoutes: [String]?
    let RouteAll: Bool?
    let CorpDNS: Bool?
    let ShieldsUp: Bool?
    let WantRunning: Bool?
    let LoggedOut: Bool?
}

func fetchPrefs() -> TSPrefs? {
    let (output, _) = runTailscale(["debug", "prefs"])
    guard let data = output.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(TSPrefs.self, from: data)
}

struct TSProfile: Decodable {
    let id: String
    let account: String
    let tailnet: String
    let selected: Bool
}

func fetchProfiles() -> [TSProfile] {
    let (output, _) = runTailscale(["switch", "--list", "--json"])
    guard let data = output.data(using: .utf8) else { return [] }
    return (try? JSONDecoder().decode([TSProfile].self, from: data)) ?? []
}

func formatBytes(_ bytes: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var idx = 0
    while value >= 1024 && idx < units.count - 1 {
        value /= 1024
        idx += 1
    }
    return String(format: idx == 0 ? "%.0f %@" : "%.1f %@", value, units[idx])
}

// MARK: - CLI helper

@discardableResult
func runTailscale(_ args: [String], timeout: TimeInterval? = nil) -> (output: String, exitCode: Int32) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tailscaleBin)
    // There is also an official Tailscale Network Extension installed on
    // this Mac. Pin this UI to the Homebrew daemon it is designed to manage;
    // otherwise the CLI can discover the other installation and the menu
    // falls back to "Unknown" or controls a different node identity.
    process.arguments = ["--socket=\(tailscaleSocket)"] + args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return ("", -1)
    }
    let deadline = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    deadline.schedule(deadline: .now() + (timeout ?? (args.first == "up" ? 120 : 12)))
    deadline.setEventHandler { if process.isRunning { process.terminate() } }
    deadline.resume()
    defer { deadline.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let output = String(data: data, encoding: .utf8) ?? ""
    return (output, process.terminationStatus)
}

func fetchStatus() -> TSStatus? {
    // tailscale exits 1 when the daemon is stopped but still prints useful
    // JSON, and status --json returns a stale cached peer list when the
    // daemon is down — callers must gate on backendState, not exit code.
    let (output, _) = runTailscale(["status", "--json"])
    guard let data = output.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(TSStatus.self, from: data)
}

// MARK: - formatting helpers

func displayName(dnsName: String?, fallback: String) -> String {
    guard let dnsName = dnsName, !dnsName.isEmpty else { return fallback }
    let trimmed = dnsName.hasSuffix(".") ? String(dnsName.dropLast()) : dnsName
    return trimmed.components(separatedBy: ".").first ?? trimmed
}

func relativeLastSeen(_ iso: String?) -> String {
    guard let iso = iso else { return "" }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var date = formatter.date(from: iso)
    if date == nil {
        formatter.formatOptions = [.withInternetDateTime]
        date = formatter.date(from: iso)
    }
    guard let date = date else { return "" }
    let interval = -date.timeIntervalSinceNow
    if interval < 60 { return "seen just now" }
    if interval < 3600 { return "seen \(Int(interval / 60))m ago" }
    if interval < 86400 { return "seen \(Int(interval / 3600))h ago" }
    return "seen \(Int(interval / 86400))d ago"
}

// MARK: - app delegate

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var statusMenu: NSMenu!
    var timer: Timer?
    var currentStatus: TSStatus?
    var currentPrefs: TSPrefs?
    var currentProfiles: [TSProfile] = []
    var refreshing = false
    var previousBackendState: String?
    var previousExitNodeID: String?
    var transportDot: TransportDotView?
    var workspaceObservers: [NSObjectProtocol] = []
    var routeStatus = "Route not checked yet"
    var dashboard: DashboardController?
    var settingsWindow: SettingsWindowController?
    var eventProcess: Process?
    var eventPipe: Pipe?
    var eventParser = JSONObjectStream()
    var eventRefresh: DispatchWorkItem?
    var terminating = false
    var refreshAgain = false
    var stateRevision = 0
    var trackingMenu = false
    weak var liveTailbarHeader: MenuConnectionHeader?
    weak var liveExitNodeHeader: MenuConnectionHeader?
    weak var liveXrayHeader: MenuConnectionHeader?
    weak var liveAccountItem: NSMenuItem?
    weak var liveNetworkItem: NSMenuItem?
    weak var liveExitNodesItem: NSMenuItem?
    var commandInProgress = false
    var animationTimer: Timer?
    var animationFrame = 0
    var loginInProgress = false
    var sleepObserver: SystemSleepObserver?
    /// Set while Tailscale is down for a sleep/wake or manual reconnect cycle.
    var pendingReconnect: ReconnectSnapshot?
    var waitingForUplink = false
    var healthTimer: Timer?
    var healthCheckRunning = false
    var networkHealth = NetworkHealthReport()
    var problemSince: Date?
    var autoRepairAttempts = 0
    var lastAutoRepair: Date?
    var repairGaveUpNotified = false
    var repairingNetwork = false
    var lastInternetProbe = Date.distantPast
    var sleepGeneration = 0
    let launchDate = Date()
    var startupRetryScheduled = false
    var daemonUpdate = DaemonUpdateState()
    var appUpdate = AppUpdateState()
    var appUpdatePolling = false
    var appUpdatePollGeneration = 0
    var appUpdateStatusSyncInFlight = false
    var relaunchingForUpdate = false
    var helperStatus = HelperStatusPresentation()
    lazy var xrayManager = XrayManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        rebuildMenu(status: nil)

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        configureXrayIntegration()

        // The menu-bar app is only a UI. Do not change the daemon state when
        // the UI launches: this would disconnect an already-working VPN and
        // discard an active exit node every time the app is restarted.
        refresh()
        startEventWatcher()
        timer = Timer(timeInterval: 15.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer!, forMode: .common)
        buildApplicationMenu()
        refreshHelperStatus()
        startSleepWakeHandling()
        startNetworkHealthMonitor()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.checkDaemonUpdate(refreshFormula: false)
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
        // Recompute the activation policy whenever the user switches Desktop or
        // full-screen Spaces: a visible window on the active Space keeps Tailbar
        // `.regular` (Dock dot + menu bar); a window left on another Space while
        // a full-screen app is active switches back to `.accessory` so clicking
        // the status item opens its menu immediately.
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyActivationPolicy()
        })
        // Cold launch is menu-bar only. A subsequent Dock/open event is
        // handled by applicationShouldHandleReopen and presents the window.
    }

    /// Creates the status item once and attaches one persistent NSMenu.
    /// Keeping the app in `.accessory` mode (matching `LSUIElement = true`) and
    /// never reassigning `statusItem.menu` lets AppKit anchor and present the
    /// native status menu cleanly over full-screen Spaces without clipping.
    func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = matrixIcon(.dim)
        statusItem.button?.image?.isTemplate = true
        if let button = statusItem.button {
            let dot = TransportDotView(frame: button.bounds)
            dot.autoresizingMask = [.width, .height]
            button.addSubview(dot)
            transportDot = dot
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusMenu = menu
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu, !trackingMenu else { return }
        populateStatusMenu(menu, status: currentStatus)
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        trackingMenu = true
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        trackingMenu = false
        rebuildMenu(status: currentStatus)
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for entry in menu.items {
            (entry.view as? MenuConnectionHeader)?.setMenuHighlighted(entry === item)
        }
    }

    func refresh() {
        if refreshing { refreshAgain = true; return }
        xrayTick()
        refreshHelperStatus()
        refreshing = true
        let revision = stateRevision
        DispatchQueue.global(qos: .userInitiated).async {
            let status = fetchStatus()
            let prefs = status != nil ? fetchPrefs() : nil
            let profiles = status != nil ? fetchProfiles() : []
            let route = self.readRouteStatus(status)
            DispatchQueue.main.async {
                if self.stateRevision != revision {
                    self.refreshing = false
                    self.refreshAgain = false
                    self.refresh()
                    return
                }
                self.notifyOnChanges(newStatus: status)
                self.currentStatus = status
                if let ver = normalizedTailscaleVersion(status?.version) {
                    self.daemonUpdate.runningVersion = ver
                }
                self.currentPrefs = prefs
                self.currentProfiles = profiles
                self.routeStatus = route
                self.rebuildMenu(status: status)
                self.applyIconUpdate(status: status)
                self.updateDashboard()
                self.refreshing = false
                if status == nil && !self.terminating && !self.startupRetryScheduled && Date().timeIntervalSince(self.launchDate) < 15 {
                    self.startupRetryScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self = self] in
                        guard let self = self else { return }
                        self.startupRetryScheduled = false
                        self.refresh()
                    }
                }
                if self.refreshAgain { self.refreshAgain = false; self.refresh() }
            }
        }
    }

    // MARK: icon — see TailbarGlyph. An 18×18 template image: dot centres at
    // 3.6 / 9 / 14.4 pt, radius 1.8 pt; unlit dots at 40 % opacity.

    enum MatrixState {
        case dim
        case connected
        case exitNode(online: Bool)
        case warning
        case wave(frame: Int)
    }

    func matrixIcon(_ state: MatrixState) -> NSImage {
        var lit = Set<Int>()
        var waveFrame: Int?
        var exitArrow: Bool?
        var warningBadge = false
        switch state {
        case .dim:
            break
        case .connected:
            lit = TailbarGlyph.connected
        case .exitNode(let online):
            lit = TailbarGlyph.connected
            exitArrow = online
        case .warning:
            lit = TailbarGlyph.connected
            warningBadge = true
        case .wave(let frame):
            waveFrame = frame
        }

        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let radius: CGFloat = 2.05
            for index in 0..<9 {
                let center = NSPoint(x: 3.0 + CGFloat(index % 3) * 6.0, y: 15.0 - CGFloat(index / 3) * 6.0)
                let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                let alpha: CGFloat
                if let frame = waveFrame {
                    alpha = TailbarGlyph.connectingAlpha(for: index, frame: frame)
                } else {
                    alpha = lit.contains(index) ? 1.0 : 0.35
                }
                NSColor.black.withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: rect).fill()
            }
            if let online = exitArrow {
                let arrow = TailbarGlyph.exitArrowPath()
                if let cg = NSGraphicsContext.current?.cgContext {
                    cg.saveGState()
                    cg.setBlendMode(.clear)
                    arrow.lineWidth = TailbarGlyph.exitArrowKnockoutWidth
                    NSColor.black.setStroke()
                    arrow.stroke()
                    cg.restoreGState()
                }
                arrow.lineWidth = TailbarGlyph.exitArrowStrokeWidth
                NSColor.black.withAlphaComponent(online ? 1.0 : 0.42).setStroke()
                arrow.stroke()
            } else if warningBadge {
                // Crisp bottom-right exclamation badge with knockout halo.
                let stem = NSBezierPath()
                stem.move(to: NSPoint(x: 14.4, y: 7.4))
                stem.line(to: NSPoint(x: 14.4, y: 4.3))
                stem.lineCapStyle = .round
                let dotRect = NSRect(x: 13.4, y: 1.2, width: 2.0, height: 2.0)
                if let cg = NSGraphicsContext.current?.cgContext {
                    cg.saveGState()
                    cg.setBlendMode(.clear)
                    stem.lineWidth = 4.0
                    NSColor.black.setStroke()
                    stem.stroke()
                    NSColor.black.setFill()
                    NSBezierPath(ovalIn: dotRect.insetBy(dx: -1.1, dy: -1.1)).fill()
                    cg.restoreGState()
                }
                stem.lineWidth = 1.9
                NSColor.black.setStroke()
                stem.stroke()
                NSColor.black.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    func currentTransportStatus() -> TransportStatus {
        let presentation = xrayManager.presentation
        let snapshot = xrayManager.data
        let selectedID = presentation.configId ?? snapshot.selectedProfileID
        let name = presentation.activeConfigName ?? snapshot.resolveConfig(id: selectedID)?.displayName
        return TransportStatus(xrayState: presentation.state, activeServerName: name)
    }

    func updateIcon(status: TSStatus?) {
        guard let button = statusItem.button else { return }

        var base: NSImage
        var description: String

        let startingService = status == nil && Date().timeIntervalSince(launchDate) < 15
        let busyTransition = commandInProgress || loginInProgress || startingService

        if busyTransition {
            startAnimatingIfNeeded()
            base = matrixIcon(.wave(frame: animationFrame))
            description = startingService ? "Tailscale: starting service…" : "Tailscale: updating…"
        } else if let status = status, let state = status.backendState {
            switch state {
            case "Running":
                if status.exitNodeStatus?.ID != nil {
                    let online = status.exitNodeStatus?.Online ?? true
                    base = matrixIcon(.exitNode(online: online))
                    description = online ? "Tailscale: connected, exit node active" : "Tailscale: exit node unreachable"
                } else {
                    base = matrixIcon(.connected)
                    description = "Tailscale: connected"
                }
                stopAnimating()
            case "Starting":
                startAnimatingIfNeeded()
                base = matrixIcon(.wave(frame: animationFrame))
                description = "Tailscale: connecting…"
            default:
                // Stopped, NeedsLogin, NoState, ...: all shown as disconnected;
                // the tooltip and menu say which.
                base = matrixIcon(.dim)
                description = state == "NeedsLogin" ? "Tailscale: needs login" : "Tailscale: disconnected"
                stopAnimating()
            }
        } else {
            base = matrixIcon(.dim)
            description = "Tailscale: unknown"
            stopAnimating()
        }

        // "Health" always includes routine status lines like "Tailscale is
        // stopped." while disconnected — only surface it as a warning when
        // we're otherwise Running and not mid-transition.
        let health = status?.health ?? []
        if !busyTransition, status?.backendState == "Running", !health.isEmpty {
            description += " — \(health.count) health warning\(health.count == 1 ? "" : "s")"
            base = matrixIcon(.warning)
        }

        let transport = currentTransportStatus()
        base.isTemplate = true
        base.accessibilityDescription = description
        button.image = base
        transportDot?.xrayState = transport.xrayState
        button.toolTip = description + "\n" + transport.summary
    }

    // Never hold a stale connecting state for a cosmetic minimum duration.
    func applyIconUpdate(status: TSStatus?) {
        updateIcon(status: status)
    }

    // Redraws the current wave frame directly, without re-deriving state from
    // (possibly stale) currentStatus. Only refresh()'s call to updateIcon —
    // which has genuinely fresh status — is allowed to stop the animation;
    // if the timer tick also re-evaluated stale status it could see a
    // pre-click "Stopped" and call stopAnimating() before a single frame
    // had a chance to show, which is exactly what was happening before.
    func renderWaveFrame() {
        guard let button = statusItem.button else { return }
        let icon = matrixIcon(.wave(frame: animationFrame))
        icon.isTemplate = true
        icon.accessibilityDescription = "Tailscale: connecting…"
        button.image = icon
    }

    func startAnimatingIfNeeded() {
        guard animationTimer == nil else { return }
        renderWaveFrame()
        animationTimer = Timer(timeInterval: TailbarGlyph.animationInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.animationFrame = (self.animationFrame + 1) % TailbarGlyph.frameCount
            self.renderWaveFrame()
        }
        RunLoop.main.add(animationTimer!, forMode: .common)
    }

    func stopAnimating() {
        animationTimer?.invalidate()
        animationTimer = nil
        animationFrame = 0
    }

    // MARK: menu

    func rebuildMenu(status: TSStatus?) {
        guard let menu = statusMenu else { return }
        if trackingMenu {
            updateOpenMenuInPlace(menu, status: status)
            return
        }
        populateStatusMenu(menu, status: status)
    }

    /// Updates live status headers, avatar and enabled states in place while
    /// the menu is open (without mutating `menu.items`), so "Updating…" /
    /// "Starting service…" transitions smoothly to "Connected" without
    /// requiring the user to close and reopen the menu bar dropdown.
    func updateOpenMenuInPlace(_ menu: NSMenu, status: TSStatus?) {
        let startingService = status == nil && Date().timeIntervalSince(launchDate) < 15
        let state = currentPrefs?.LoggedOut == true ? "NeedsLogin" : (status?.backendState ?? (startingService ? "StartingService" : "Unknown"))
        let busy = loginInProgress || commandInProgress
        let title = busy ? "Updating…" : (["Running": "Connected", "Stopped": "Disconnected", "Starting": "Connecting…", "StartingService": "Starting service…", "NeedsLogin": "Needs login"][state] ?? state)

        liveTailbarHeader?.update(
            state: title,
            connected: state == "Running",
            enabled: !busy && ["Running", "Stopped", "NeedsLogin"].contains(state)
        ) { [weak self, weak menu] in
            menu?.cancelTracking()
            guard let self = self else { return }
            if state == "NeedsLogin" { self.startConnectOrLogin() }
            else { self.toggleConnection(NSMenuItem()) }
        }

        if let exitHeader = liveExitNodeHeader {
            if let quickExit = resolveQuickExitNode(
                status: status,
                preferredTarget: UserDefaults.standard.string(forKey: "TailbarLastExitNodeTarget")
            ) {
                let exitSubtitle: String
                if busy {
                    exitSubtitle = "Updating…"
                } else if quickExit.active {
                    exitSubtitle = quickExit.online ? "Active · \(quickExit.name)" : "\(quickExit.name) (offline)"
                } else if !quickExit.online {
                    exitSubtitle = "Off · \(quickExit.name) (offline)"
                } else {
                    exitSubtitle = "Off · \(quickExit.name)"
                }
                let exitEnabled = !busy && state == "Running" && (quickExit.active || (quickExit.online && !quickExit.targetIP.isEmpty))
                exitHeader.update(
                    state: exitSubtitle,
                    connected: quickExit.active && state == "Running",
                    enabled: exitEnabled
                ) { [weak self, weak menu] in
                    menu?.cancelTracking()
                    guard let self = self else { return }
                    self.applyExitNode(target: quickExit.active ? "" : quickExit.targetIP)
                }
            } else {
                exitHeader.update(state: "Unavailable", connected: false, enabled: false) {}
            }
        }

        if let xrayHeader = liveXrayHeader {
            let xrayPresentation = xrayManager.presentation
            let xraySnapshot = xrayManager.data
            let selectedXrayID = xraySnapshot.selectedProfileID
            let selectedXrayName = xraySnapshot.resolveConfig(id: selectedXrayID)?.displayName
            let xrayDisplayName = xrayPresentation.activeConfigName ?? selectedXrayName
            let xrayPingID = xrayPresentation.configId ?? selectedXrayID
            let xrayPingResult = xrayPingID.flatMap { xrayManager.pingResult(for: $0) }
            let xraySubtitle = xrayMenuHeaderSubtitle(presentation: xrayPresentation,
                                                      activeName: xrayDisplayName,
                                                      pingResult: xrayPingResult)
            let xrayHeaderEnabled = !xrayPresentation.isBusy
                && xrayPresentation.helperReachable
                && (xrayPresentation.isOn || selectedXrayID != nil)
            xrayHeader.update(
                state: xraySubtitle,
                connected: xrayPresentation.isOn,
                enabled: xrayHeaderEnabled
            ) { [weak self, weak menu] in
                menu?.cancelTracking()
                guard let self = self else { return }
                if !xrayPresentation.isOn && selectedXrayID == nil {
                    self.showXrayDashboard(nil)
                } else {
                    self.toggleXrayMenuAction(NSMenuItem())
                }
            }
        }

        if let accountItem = liveAccountItem {
            let selfUser = status?.selfNode?.UserID.flatMap { status?.user?[String($0)] }
            let accountName = currentProfiles.first(where: { $0.selected })?.account ?? selfUser?.LoginName ?? status?.currentTailnet?.Name ?? "Account"
            let tailnetName = status?.currentTailnet?.Name ?? selfUser?.DisplayName ?? "Account"
            let profilePicURL = selfUser?.ProfilePicURL
            AccountAvatarCache.shared.fetchIfNeeded(urlString: profilePicURL) { [weak self] in
                guard let self else { return }
                self.rebuildMenu(status: self.currentStatus)
            }
            accountItem.attributedTitle = makeAccountMenuAttributedTitle(primary: accountName, secondary: tailnetName)
            accountItem.image = makeAccountAvatarImage(
                for: selfUser?.DisplayName ?? accountName,
                photo: AccountAvatarCache.shared.cachedPhoto(for: profilePicURL)
            )
        }

        let hasPeers = !(status?.peer?.isEmpty ?? true)
        liveNetworkItem?.isEnabled = state == "Running" && hasPeers
        liveExitNodesItem?.isEnabled = state == "Running" && !busy
    }

    /// Repopulates the persistent status menu in place. Never assign
    /// `statusItem.menu`: AppKit cancels menu tracking when that property is
    /// reassigned, and auto-presented menus are suppressed in full-screen
    /// Spaces for `.regular` apps with windows on another Space.
    func populateStatusMenu(_ menu: NSMenu, status: TSStatus?) {
        guard !trackingMenu else { return }
        menu.autoenablesItems = false
        if menu.delegate == nil { menu.delegate = self }
        menu.removeAllItems()
        liveTailbarHeader = nil
        liveExitNodeHeader = nil
        liveXrayHeader = nil
        liveAccountItem = nil
        liveNetworkItem = nil
        liveExitNodesItem = nil
        let startingService = status == nil && Date().timeIntervalSince(launchDate) < 15
        let state = currentPrefs?.LoggedOut == true ? "NeedsLogin" : (status?.backendState ?? (startingService ? "StartingService" : "Unknown"))
        let busy = loginInProgress || commandInProgress
        let title = busy ? "Updating…" : (["Running": "Connected", "Stopped": "Disconnected", "Starting": "Connecting…", "StartingService": "Starting service…", "NeedsLogin": "Needs login"][state] ?? state)
        let header = NSMenuItem()
        let tailbarView = MenuConnectionHeader(state: title, connected: state == "Running",
            enabled: !busy && ["Running", "Stopped", "NeedsLogin"].contains(state)) { [weak self, weak menu] in
                menu?.cancelTracking()
                guard let self = self else { return }
                if state == "NeedsLogin" { self.startConnectOrLogin() }
                else { self.toggleConnection(NSMenuItem()) }
            }
        header.view = tailbarView
        liveTailbarHeader = tailbarView
        menu.addItem(header)

        // Exit Node quick toggle right between Tailbar and Xray; the node itself
        // is chosen in the existing `Exit Nodes` submenu below and remembered.
        if let quickExit = resolveQuickExitNode(
            status: status,
            preferredTarget: UserDefaults.standard.string(forKey: "TailbarLastExitNodeTarget")
        ) {
            let exitSubtitle: String
            if busy {
                exitSubtitle = "Updating…"
            } else if quickExit.active {
                exitSubtitle = quickExit.online ? "Active · \(quickExit.name)" : "\(quickExit.name) (offline)"
            } else if !quickExit.online {
                exitSubtitle = "Off · \(quickExit.name) (offline)"
            } else {
                exitSubtitle = "Off · \(quickExit.name)"
            }
            let exitHeaderEnabled = !busy && state == "Running" && (quickExit.active || (quickExit.online && !quickExit.targetIP.isEmpty))
            let exitHeader = NSMenuItem()
            let exitView = MenuConnectionHeader(title: "Exit Node",
                state: exitSubtitle,
                connected: quickExit.active && state == "Running",
                enabled: exitHeaderEnabled) { [weak self, weak menu] in
                    menu?.cancelTracking()
                    guard let self = self else { return }
                    self.applyExitNode(target: quickExit.active ? "" : quickExit.targetIP)
                }
            exitHeader.view = exitView
            liveExitNodeHeader = exitView
            menu.addItem(exitHeader)
        }

        // Xray quick toggle right beneath Tailbar/Exit Node so the tunnel can be
        // switched without opening the Xray submenu or Dashboard.
        let xrayPresentation = xrayManager.presentation
        let xraySnapshot = xrayManager.data
        let selectedXrayID = xraySnapshot.selectedProfileID
        let selectedXrayName = xraySnapshot.resolveConfig(id: selectedXrayID)?.displayName
        let xrayDisplayName = xrayPresentation.activeConfigName ?? selectedXrayName
        let xrayPingID = xrayPresentation.configId ?? selectedXrayID
        let xrayPingResult = xrayPingID.flatMap { xrayManager.pingResult(for: $0) }
        let xraySubtitle = xrayMenuHeaderSubtitle(presentation: xrayPresentation,
                                                  activeName: xrayDisplayName,
                                                  pingResult: xrayPingResult)
        let xrayHeaderEnabled = !xrayPresentation.isBusy
            && xrayPresentation.helperReachable
            && (xrayPresentation.isOn || selectedXrayID != nil)
        let xrayHeader = NSMenuItem()
        let xrayView = MenuConnectionHeader(title: "Xray",
            state: xraySubtitle,
            connected: xrayPresentation.isOn,
            enabled: xrayHeaderEnabled) { [weak self, weak menu] in
                menu?.cancelTracking()
                guard let self = self else { return }
                if !xrayPresentation.isOn && selectedXrayID == nil {
                    self.showXrayDashboard(nil)
                } else {
                    self.toggleXrayMenuAction(NSMenuItem())
                }
            }
        xrayHeader.view = xrayView
        liveXrayHeader = xrayView
        menu.addItem(xrayHeader)
        menu.addItem(.separator())

        let selfUser = status?.selfNode?.UserID.flatMap { status?.user?[String($0)] }
        let accountName = currentProfiles.first(where: { $0.selected })?.account ?? selfUser?.LoginName ?? status?.currentTailnet?.Name ?? "Account"
        let tailnetName = status?.currentTailnet?.Name ?? selfUser?.DisplayName ?? "Account"
        let profilePicURL = selfUser?.ProfilePicURL
        AccountAvatarCache.shared.fetchIfNeeded(urlString: profilePicURL) { [weak self] in
            guard let self else { return }
            self.rebuildMenu(status: self.currentStatus)
        }
        let account = NSMenuItem(title: accountName, action: nil, keyEquivalent: "")
        account.attributedTitle = makeAccountMenuAttributedTitle(primary: accountName, secondary: tailnetName)
        account.image = makeAccountAvatarImage(
            for: selfUser?.DisplayName ?? accountName,
            photo: AccountAvatarCache.shared.cachedPhoto(for: profilePicURL)
        )
        account.submenu = buildAccountMenu()
        liveAccountItem = account
        menu.addItem(account)
        menu.addItem(.separator())

        if let me = status?.selfNode, let ip = me.TailscaleIPs?.first {
            let name = displayName(dnsName: me.DNSName, fallback: "This Mac")
            let device = NSMenuItem(title: "This Device: \(name) (\(ip))", action: #selector(copyToClipboard(_:)), keyEquivalent: "")
            device.target = self
            device.representedObject = ip
            device.toolTip = "Copy this device's Tailscale address"
            menu.addItem(device)
        }
        let network = NSMenuItem(title: "Network Devices", action: nil, keyEquivalent: "")
        let devices = NSMenu()
        let peers = status?.peer?.values.sorted {
            displayName(dnsName: $0.DNSName, fallback: $0.HostName ?? "") <
            displayName(dnsName: $1.DNSName, fallback: $1.HostName ?? "")
        } ?? []
        for peer in peers { devices.addItem(peerMenuItem(peer)) }
        network.submenu = devices
        network.isEnabled = state == "Running" && !peers.isEmpty
        liveNetworkItem = network
        menu.addItem(network)
        menu.addItem(.separator())

        let exit = NSMenuItem(title: "Exit Nodes", action: nil, keyEquivalent: "")
        exit.submenu = buildExitNodeMenu(status: status)
        exit.isEnabled = state == "Running" && !busy
        liveExitNodesItem = exit
        menu.addItem(exit)
        let xrayItem = NSMenuItem(title: "Xray", action: nil, keyEquivalent: "")
        xrayItem.submenu = buildXrayMenu()
        xrayItem.isEnabled = true
        menu.addItem(xrayItem)

        // Surface an active broken-network warning at the top level so it is
        // immediately actionable; everything else lives in Network Tools.
        if !networkHealth.problems.isEmpty && !repairingNetwork {
            let shortWarning = xrayMenuTruncatedText(networkHealth.line, maxLength: 36)
            let warning = NSMenuItem(title: shortWarning, action: #selector(repairNetwork(_:)), keyEquivalent: "")
            warning.target = self
            warning.isEnabled = !busy && pendingReconnect == nil
            warning.toolTip = "\(networkHealth.line)\nClick to repair: stop Tailscale, restart Wi-Fi, reconnect"
            warning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Network warning")
            menu.addItem(warning)
        }
        let toolsItem = NSMenuItem(title: "Network Tools", action: nil, keyEquivalent: "")
        toolsItem.submenu = buildNetworkToolsMenu(state: state, busy: busy)
        toolsItem.isEnabled = true
        menu.addItem(toolsItem)
        menu.addItem(.separator())

        // Update actions are only surfaced when an update is actually available.
        if appUpdate.updateAvailable || appUpdate.updating {
            let title = appUpdate.updating
                ? (appUpdate.progress.isEmpty ? "Updating Tailbar…" : appUpdate.progress)
                : "Update Tailbar to v\(appUpdate.latestVersion ?? "")…"
            let appUpdateItem = NSMenuItem(title: title, action: #selector(installAppUpdateFromMenu(_:)), keyEquivalent: "")
            appUpdateItem.target = self
            appUpdateItem.isEnabled = !busy && !appUpdate.updating
            appUpdateItem.toolTip = "Download and install the latest Tailbar release"
            menu.addItem(appUpdateItem)
        }
        if let updateTitle = daemonUpdate.menuUpdateTitle {
            let updateItem = NSMenuItem(title: updateTitle, action: #selector(upgradeDaemon(_:)), keyEquivalent: "")
            updateItem.target = self
            updateItem.isEnabled = !busy && !daemonUpdate.updating && pendingReconnect == nil
            updateItem.toolTip = "Upgrade Homebrew tailscale and restart tailscaled"
            menu.addItem(updateItem)
        }
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettingsWindow(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let open = NSMenuItem(title: "Open Tailbar", action: #selector(showDashboard(_:)), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit", action: #selector(quitApp(_:)), keyEquivalent: "q")
        quit.target = self
        quit.toolTip = "Disconnect Tailscale and quit Tailbar"
        menu.addItem(quit)
    }

    func buildNetworkToolsMenu(state: String, busy: Bool) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        if repairingNetwork {
            let repairing = NSMenuItem(title: "Repairing network…", action: nil, keyEquivalent: "")
            repairing.isEnabled = false
            submenu.addItem(repairing)
        } else if pendingReconnect != nil {
            let title = waitingForUplink ? "Tailscale reconnects when Wi-Fi is back" : "Reconnecting Tailscale…"
            let waiting = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            waiting.isEnabled = false
            submenu.addItem(waiting)
        } else {
            let reconnect = NSMenuItem(title: "Reconnect Tailscale", action: #selector(reconnectTailscale(_:)), keyEquivalent: "")
            reconnect.target = self
            reconnect.isEnabled = state == "Running" && !busy
            reconnect.toolTip = "Disconnect, wait for the network, then connect again"
            submenu.addItem(reconnect)
            let repair = NSMenuItem(title: "Repair Network", action: #selector(repairNetwork(_:)), keyEquivalent: "")
            repair.target = self
            repair.isEnabled = !busy
            repair.toolTip = "Stop Tailscale, restart Wi-Fi, then restore Tailscale"
            submenu.addItem(repair)
        }

        submenu.addItem(.separator())
        let diagnostics = NSMenuItem(title: "Diagnostics…", action: #selector(showDiagnosticsFromMenu(_:)), keyEquivalent: "")
        diagnostics.target = self
        submenu.addItem(diagnostics)
        return submenu
    }

    @objc func installAppUpdateFromMenu(_ sender: NSMenuItem) {
        installAppUpdate()
    }

    func buildAccountMenu() -> NSMenu {
        let menu = buildSwitchAccountMenu()
        menu.addItem(.separator())
        let admin = NSMenuItem(title: "Admin console…", action: #selector(openAdminConsole), keyEquivalent: "")
        admin.target = self
        menu.addItem(admin)
        let logout = NSMenuItem(title: "Log out", action: #selector(logOut), keyEquivalent: "")
        logout.target = self
        menu.addItem(logout)
        return menu
    }

    func buildSwitchAccountMenu() -> NSMenu {
        let submenu = NSMenu()
        if currentProfiles.isEmpty {
            let item = NSMenuItem(title: "(unavailable)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            submenu.addItem(item)
            return submenu
        }
        for profile in currentProfiles {
            let item = NSMenuItem(title: "\(profile.account) — \(profile.tailnet)", action: #selector(switchAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.state = profile.selected ? .on : .off
            submenu.addItem(item)
        }
        return submenu
    }

    func buildExitNodeMenu(status: TSStatus?) -> NSMenu {
        let submenu = NSMenu()
        let activeID = status?.exitNodeStatus?.ID

        let noneItem = NSMenuItem(title: "None", action: #selector(selectExitNode(_:)), keyEquivalent: "")
        noneItem.target = self
        noneItem.representedObject = ""
        noneItem.state = (activeID == nil) ? .on : .off
        submenu.addItem(noneItem)

        let allPeers: [TSPeer] = status?.peer.map { Array($0.values) } ?? []
        let candidates = allPeers.filter { $0.ExitNodeOption == true }
            .sorted { displayName(dnsName: $0.DNSName, fallback: $0.HostName ?? "") < displayName(dnsName: $1.DNSName, fallback: $1.HostName ?? "") }

        if !candidates.isEmpty {
            submenu.addItem(NSMenuItem.separator())
            for peer in candidates {
                let name = displayName(dnsName: peer.DNSName, fallback: peer.HostName ?? "unknown")
                let item = NSMenuItem(title: name, action: #selector(selectExitNode(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = peer.TailscaleIPs?.first ?? ""
                item.state = (peer.ID != nil && peer.ID == activeID) ? .on : .off
                submenu.addItem(item)
            }
        }

        submenu.addItem(NSMenuItem.separator())

        let allowLAN = NSMenuItem(title: "Allow local network access", action: #selector(toggleAllowLAN(_:)), keyEquivalent: "")
        allowLAN.target = self
        allowLAN.state = (currentPrefs?.ExitNodeAllowLANAccess == true) ? .on : .off
        submenu.addItem(allowLAN)

        let advertise = NSMenuItem(title: "Run this device as exit node", action: #selector(toggleAdvertiseExitNode(_:)), keyEquivalent: "")
        advertise.target = self
        advertise.state = (currentPrefs?.AdvertiseRoutes?.contains("0.0.0.0/0") == true) ? .on : .off
        submenu.addItem(advertise)

        return submenu
    }

    func buildPreferencesMenu() -> NSMenu {
        let submenu = NSMenu()

        let acceptRoutes = NSMenuItem(title: "Use Tailscale subnets", action: #selector(togglePref(_:)), keyEquivalent: "")
        acceptRoutes.target = self
        acceptRoutes.representedObject = "accept-routes"
        acceptRoutes.state = (currentPrefs?.RouteAll == true) ? .on : .off
        submenu.addItem(acceptRoutes)

        let acceptDNS = NSMenuItem(title: "Use Tailscale DNS", action: #selector(togglePref(_:)), keyEquivalent: "")
        acceptDNS.target = self
        acceptDNS.representedObject = "accept-dns"
        acceptDNS.state = (currentPrefs?.CorpDNS == true) ? .on : .off
        submenu.addItem(acceptDNS)

        let allowIncoming = NSMenuItem(title: "Allow incoming connections", action: #selector(togglePref(_:)), keyEquivalent: "")
        allowIncoming.target = self
        allowIncoming.representedObject = "allow-incoming"
        allowIncoming.state = (currentPrefs?.ShieldsUp == false) ? .on : .off
        submenu.addItem(allowIncoming)

        submenu.addItem(NSMenuItem.separator())

        let launchAtLogin = NSMenuItem(title: "Launch at login", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        launchAtLogin.target = self
        launchAtLogin.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        submenu.addItem(launchAtLogin)

        return submenu
    }

    func peerMenuItem(_ peer: TSPeer) -> NSMenuItem {
        let name = displayName(dnsName: peer.DNSName, fallback: peer.HostName ?? "unknown")
        let online = peer.Online == true
        let dot = online ? "●" : "○"
        let osTag = peer.OS.map { " [\($0)]" } ?? ""
        let title = "\(dot) \(name)\(osTag)"

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        let statusLine = NSMenuItem(title: online ? "Online" : relativeLastSeen(peer.LastSeen), action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        submenu.addItem(statusLine)

        if let ip = peer.TailscaleIPs?.first {
            let ipLine = NSMenuItem(title: ip, action: nil, keyEquivalent: "")
            ipLine.isEnabled = false
            submenu.addItem(ipLine)
        }

        if let relay = peer.Relay, !relay.isEmpty {
            let relayItem = NSMenuItem(title: "Relay: \(relay)", action: nil, keyEquivalent: "")
            relayItem.isEnabled = false
            submenu.addItem(relayItem)
        }

        if let tx = peer.TxBytes, let rx = peer.RxBytes, tx + rx > 0 {
            let trafficItem = NSMenuItem(title: "↑ \(formatBytes(tx))   ↓ \(formatBytes(rx))", action: nil, keyEquivalent: "")
            trafficItem.isEnabled = false
            submenu.addItem(trafficItem)
        }

        submenu.addItem(NSMenuItem.separator())

        if let ip = peer.TailscaleIPs?.first {
            let copyIP = NSMenuItem(title: "Copy IP", action: #selector(copyToClipboard(_:)), keyEquivalent: "")
            copyIP.target = self
            copyIP.representedObject = ip
            submenu.addItem(copyIP)

            let pingItem = NSMenuItem(title: "Ping", action: #selector(pingPeer(_:)), keyEquivalent: "")
            pingItem.target = self
            pingItem.representedObject = ip
            submenu.addItem(pingItem)

            let openItem = NSMenuItem(title: "Open in browser", action: #selector(openInBrowser(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = ip
            submenu.addItem(openItem)

            let sendFileItem = NSMenuItem(title: "Send file…", action: #selector(sendFileToPeer(_:)), keyEquivalent: "")
            sendFileItem.target = self
            sendFileItem.representedObject = ip
            submenu.addItem(sendFileItem)
        }

        if let dnsName = peer.DNSName, !dnsName.isEmpty {
            let copyDNS = NSMenuItem(title: "Copy DNS name", action: #selector(copyToClipboard(_:)), keyEquivalent: "")
            copyDNS.target = self
            copyDNS.representedObject = dnsName.hasSuffix(".") ? String(dnsName.dropLast()) : dnsName
            submenu.addItem(copyDNS)
        }

        item.submenu = submenu
        return item
    }

    // MARK: actions

    @objc func quitApp(_ sender: NSMenuItem) {
        NSApp.terminate(nil)
    }

    @objc func toggleConnection(_ sender: NSMenuItem) {
        guard !commandInProgress && !loginInProgress else { return }
        let isRunning = currentStatus?.backendState == "Running"
        if isRunning {
            commandInProgress = true
            updateDashboard()
            DispatchQueue.global(qos: .userInitiated).async {
                let (output, code) = runTailscale(["down"])
                DispatchQueue.main.async {
                    self.commandInProgress = false
                    if code != 0 { self.showConnectError(output) }
                    self.refresh()
                }
            }
        } else {
            startConnectOrLogin()
        }
    }

    // Shared by the Connect toggle and the explicit Log in… item. Guards
    // against firing a second `tailscale up --reset` while one is already
    // in flight: each `up` call cancels any previous one still waiting on
    // browser auth (surfaces as "context canceled" / a fresh AuthURL each
    // time), so a second click while mid-login was silently restarting the
    // login instead of completing it. If a login is already in progress,
    // just re-open whatever AuthURL is currently pending.
    func startConnectOrLogin() {
        if loginInProgress {
            DispatchQueue.global(qos: .userInitiated).async {
                if let status = fetchStatus(), let urlString = status.authURL, !urlString.isEmpty, let url = URL(string: urlString) {
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
            }
            return
        }
        // Connecting by hand ends a pending sleep/wake reconnect.
        pendingReconnect = nil

        loginInProgress = true
        updateDashboard()
        // Cached state only on the main thread. All CLI/network work is below.
        let prefsBefore = currentPrefs
        let statusBefore = currentStatus
        let exitNodeTargetBefore = exitNodeTarget(of: statusBefore)
        let wantAcceptRoutes = preferredAcceptRoutes()
        let resetArgs = tailscaleUpResetArgs(
            prefs: prefsBefore,
            exitNodeTarget: exitNodeTargetBefore,
            acceptRoutes: wantAcceptRoutes
        )
        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.global(qos: .userInitiated).async { self.pollAndOpenAuthURL() }
            // Prefer bare `tailscale up` first: it sets WantRunning without
            // rewriting any user prefs. Only fall back to an atomic
            // `up --reset --accept-routes=...` when bare `up` fails (e.g.
            // login/re-auth or CLI flag mismatch), so `--accept-routes` is
            // never wiped to `false` on routine connects.
            func runWithSocketRetry(_ args: [String]) -> (output: String, exitCode: Int32) {
                var result = runTailscale(args)
                var daemonRetries = 0
                while result.exitCode != 0 && daemonRetries < 10 &&
                      (result.output.contains("dial unix /var/run/tailscaled.socket") ||
                       result.output.lowercased().contains("failed to connect to local tailscale daemon")) {
                    Thread.sleep(forTimeInterval: 1.0)
                    daemonRetries += 1
                    result = runTailscale(args)
                }
                return result
            }

            var (output, code) = runWithSocketRetry(["up"])
            if code == 0 {
                // Heal stale RouteAll=false left behind by an earlier reset
                // unless the user explicitly disabled subnet routes.
                if wantAcceptRoutes, let current = fetchPrefs(), current.RouteAll == false {
                    runTailscale(["set", "--accept-routes=true"], timeout: 20)
                }
            } else {
                (output, code) = runWithSocketRetry(resetArgs)
                restorePrefsAfterReset(prefsBefore, exitNodeTarget: exitNodeTargetBefore, acceptRoutes: wantAcceptRoutes)
            }
            if code != 0 {
                DispatchQueue.main.async { self.showConnectError(output) }
            }
            DispatchQueue.main.async {
                self.loginInProgress = false
                self.refresh()
            }
        }
    }

    func showConnectError(_ output: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn't connect"
        alert.informativeText = output.isEmpty ? "tailscale up failed with no output." : output
        alert.alertStyle = .warning
        alert.runModal()
    }

    // `tailscale up` obtains a login URL from the control server but, unlike
    // running it in an interactive terminal, doesn't reliably auto-open it
    // in a browser when invoked from a plain Process() like ours. Poll
    // status for a few seconds and open it ourselves as soon as it appears.
    func pollAndOpenAuthURL() {
        var openedURL: String?
        for _ in 0..<24 {
            if let status = fetchStatus(), let urlString = status.authURL, !urlString.isEmpty {
                if openedURL != urlString, let url = URL(string: urlString) {
                    openedURL = urlString
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
            } else if openedURL != nil {
                return // AuthURL cleared — login completed (or cancelled)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    @objc func switchAccount(_ sender: NSMenuItem) {
        guard let profileID = sender.representedObject as? String else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            runTailscale(["switch", profileID])
            DispatchQueue.main.async { self.refresh() }
        }
    }

    @objc func logOut(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = "Log out of Tailscale?"
        alert.informativeText = "This disconnects and invalidates this device's key. You'll need to re-authenticate to reconnect."
        alert.addButton(withTitle: "Log Out")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let (output, code) = runTailscale(["logout"])
            DispatchQueue.main.async {
                self.loginInProgress = false
                if code != 0 {
                    self.showConnectError(output.isEmpty ? "tailscale logout failed (exit code \(code))." : output)
                }
                self.refresh()
            }
        }
    }

    @objc func logIn(_ sender: NSMenuItem) {
        startConnectOrLogin()
    }

    @objc func copyToClipboard(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    @objc func openInBrowser(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String, let url = URL(string: "http://\(ip)") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func openAdminConsole(_ sender: NSMenuItem) {
        if let url = URL(string: "https://login.tailscale.com/admin/machines") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func selectExitNode(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? String else { return }
        applyExitNode(target: target)
    }

    func applyExitNode(target: String) {
        guard !commandInProgress, !loginInProgress else { return }
        if !target.isEmpty {
            UserDefaults.standard.set(target, forKey: "TailbarLastExitNodeTarget")
        }
        commandInProgress = true
        updateDashboard()
        let allowLAN = currentPrefs?.ExitNodeAllowLANAccess == true
        DispatchQueue.global(qos: .userInitiated).async {
            let (output, code) = runTailscale(["set", "--exit-node=\(target)", "--exit-node-allow-lan-access=\(allowLAN)"])
            DispatchQueue.main.async {
                self.commandInProgress = false
                if code != 0 { self.showConnectError(output) }
                self.refresh()
            }
        }
    }

    @objc func toggleAllowLAN(_ sender: NSMenuItem) {
        let newValue = !(currentPrefs?.ExitNodeAllowLANAccess == true)
        DispatchQueue.global(qos: .userInitiated).async {
            runTailscale(["set", "--exit-node-allow-lan-access=\(newValue)"])
            DispatchQueue.main.async { self.refresh() }
        }
    }

    @objc func toggleAdvertiseExitNode(_ sender: NSMenuItem) {
        let newValue = !(currentPrefs?.AdvertiseRoutes?.contains("0.0.0.0/0") == true)
        DispatchQueue.global(qos: .userInitiated).async {
            runTailscale(["set", "--advertise-exit-node=\(newValue)"])
            DispatchQueue.main.async { self.refresh() }
        }
    }

    // The watchdog daemon repairs a missing default route within ~5s (the
    // known exit-node-teardown bug), but the app can surface it immediately
    // instead of leaving the user staring at a silently broken connection.
    func verifyRouteAfterExitNodeChange() {
        Thread.sleep(forTimeInterval: 1.5)
        let hasRoute = checkDefaultRouteExists()
        if !hasRoute {
            postNotification(title: "Repairing network route", body: "Default route was dropped after the exit-node change — the watchdog is restoring it.")
        }
    }

    func checkDefaultRouteExists() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-rn", "-f", "inet"]
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
        } catch {
            return true
        }
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        return output.split(separator: "\n").contains { $0.split(whereSeparator: { $0.isWhitespace }).first == "default" }
    }

    @objc func togglePref(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let prefs = currentPrefs
        DispatchQueue.global(qos: .userInitiated).async {
            switch key {
            case "accept-routes":
                let newVal = !(prefs?.RouteAll == true)
                setPreferredAcceptRoutes(newVal)
                runTailscale(["set", "--accept-routes=\(newVal)"])
            case "accept-dns":
                let newVal = !(prefs?.CorpDNS == true)
                runTailscale(["set", "--accept-dns=\(newVal)"])
            case "allow-incoming":
                let currentlyAllowed = (prefs?.ShieldsUp == false)
                let newAllowed = !currentlyAllowed
                runTailscale(["set", "--shields-up=\(!newAllowed)"])
            case "allow-lan":
                let newVal = !(prefs?.ExitNodeAllowLANAccess == true)
                runTailscale(["set", "--exit-node-allow-lan-access=\(newVal)"])
            default:
                break
            }
            DispatchQueue.main.async { self.refresh() }
        }
    }

    @objc func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // reflect whatever the actual status ends up being on next refresh
        }
        refresh()
    }

    @objc func showHealthWarnings(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = "Tailscale health warnings"
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.runModal()
    }

    @objc func sendFileToPeer(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? String else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Send file via Taildrop"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let (output, code) = runTailscale(["file", "cp", url.path, "\(target):"])
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = code == 0 ? "File sent" : "Send failed"
                alert.informativeText = output.isEmpty ? "\(url.lastPathComponent) → \(target)" : output
                alert.alertStyle = code == 0 ? .informational : .warning
                alert.runModal()
            }
        }
    }

    // MARK: notifications

    func notifyOnChanges(newStatus: TSStatus?) {
        let newBackendState = newStatus?.backendState
        let newExitID = newStatus?.exitNodeStatus?.ID
        // A reconnect cycle reports its own outcome; skip the down/up churn.
        guard pendingReconnect == nil else {
            previousBackendState = newBackendState
            previousExitNodeID = newExitID
            return
        }

        if let prev = previousBackendState, let new = newBackendState, prev != new {
            if new == "Running" {
                postNotification(title: "Tailscale connected", body: nil)
            } else if prev == "Running" {
                postNotification(title: "Tailscale disconnected", body: "State: \(new)")
            }
        }

        if previousBackendState != nil, previousExitNodeID != newExitID {
            if let id = newExitID {
                let name = newStatus?.peer?.values.first(where: { $0.ID == id })
                    .map { displayName(dnsName: $0.DNSName, fallback: $0.HostName ?? "unknown") } ?? "unknown"
                postNotification(title: "Exit node enabled", body: name)
            } else if previousExitNodeID != nil {
                postNotification(title: "Exit node disabled", body: nil)
            }
        }

        previousBackendState = newBackendState
        previousExitNodeID = newExitID
    }

    func postNotification(title: String, body: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let body = body { content.body = body }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    @objc func pingPeer(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let (output, _) = runTailscale(["ping", "-c", "3", ip])
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Ping \(ip)"
                alert.informativeText = output.isEmpty ? "No output" : output
                alert.alertStyle = .informational
                alert.runModal()
            }
        }
    }
}

let app = NSApplication.shared
if CommandLine.arguments.contains("--self-test") {
    runInterfaceSelfTests()
    if selfTestFailureCount > 0 {
        print("\(selfTestFailureCount) self-test(s) failed")
        exit(1)
    }
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
// Start as a menu-bar accessory by default (LSUIElement=true, matching native
// Tailscale); opening Dashboard or Settings opts into .regular only while
// windows are open. Status item clicks are handled explicitly via popUp so
// they never activate the app or switch Spaces from a full-screen Space.
app.setActivationPolicy(TailbarPreferences.hideDockWhenClosed ? .accessory : .regular)
app.run()

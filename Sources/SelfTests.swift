import AppKit

var selfTestFailureCount = 0

func selfTestCheck(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() {
        print("PASS: \(message)")
    } else {
        selfTestFailureCount += 1
        print("FAIL: \(message)")
    }
}

func runInterfaceSelfTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }
    let sample = Data("{\n\t\"State\":5,\"nested\":{\"text\":\"} { \\\" Привет\"}\n}\n{\"State\":6}\n".utf8)
    var parser = JSONObjectStream()
    var events: [[String: Any]] = []
    for byte in sample { events += parser.feed(Data([byte])) }
    check(events.count == 2, "fragmented JSON and UTF-8, nested objects, escaped quotes")
    check(events.first?["State"] as? Int == 5 && events.last?["State"] as? Int == 6, "Starting → Running order preserved")
    check(parser.feed(Data("{}\n{}\n".utf8)).count == 2, "coalesced empty events")
    check(parser.feed(Data(" \n".utf8)).isEmpty, "whitespace is ignored")
    let delegate = AppDelegate()
    let connectedIcon = delegate.matrixIcon(.connected)
    let exitOnlineIcon = delegate.matrixIcon(.exitNode(online: true))
    let exitOfflineIcon = delegate.matrixIcon(.exitNode(online: false))
    for state in [AppDelegate.MatrixState.dim, .connected, .exitNode(online: true), .exitNode(online: false), .warning, .wave(frame: 15)] {
        let icon = delegate.matrixIcon(state)
        check(icon.tiffRepresentation != nil, "status icon renders")
        check(icon.isTemplate, "status icon stays a template image")
    }
    check(connectedIcon.tiffRepresentation != exitOnlineIcon.tiffRepresentation,
          "Exit Node icon adds a right-pointing arrow to the T glyph")
    check(exitOnlineIcon.tiffRepresentation != exitOfflineIcon.tiffRepresentation,
          "offline Exit Node icon renders a distinct dim/warning indicator")
    let arrowBounds = TailbarGlyph.exitArrowPath().bounds
    check(arrowBounds.minX >= 7 && arrowBounds.maxX <= 16.5 &&
          arrowBounds.minY >= 0.5 && arrowBounds.maxY <= 7.5 &&
          TailbarGlyph.exitArrowKnockoutWidth > TailbarGlyph.exitArrowStrokeWidth,
          "Exit Node arrow spans bottom-centre to bottom-right with a knockout halo")
    check(delegate.animationTimer == nil, "no animation while idle")
    let fixture = Data(#"{"BackendState":"Running","Self":{"TailscaleIPs":["100.64.0.1"],"DNSName":"mac.test.","UserID":1},"Peer":{"node":{"ID":"exit1","HostName":"demo-exit","TailscaleIPs":["100.64.0.2"],"Online":true,"ExitNodeOption":true,"UserID":1}},"ExitNodeStatus":{"ID":"exit1","Online":true},"User":{"1":{"LoginName":"test@example.invalid","DisplayName":"Test owner"}}}"#.utf8)
    check((Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool) == true,
          "LSUIElement is enabled so the status item can present menus over full-screen Spaces")
    let menuDelegate = AppDelegate()
    menuDelegate.configureStatusItem()
    let persistentMenu = menuDelegate.statusMenu!
    check(menuDelegate.statusItem.menu === persistentMenu,
          "status item attaches one persistent native NSMenu")
    let transportDot = TransportDotView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
    check(transportDot.hitTest(NSPoint(x: 9, y: 9)) == nil,
          "transport dot never steals status item clicks")
    check(TransportDotView.dotColor(for: .running)?.isEqual(NSColor.systemGreen) == true &&
          TransportDotView.dotColor(for: .starting)?.isEqual(NSColor.systemOrange) == true &&
          TransportDotView.dotColor(for: .failed)?.isEqual(NSColor.systemRed) == true &&
          TransportDotView.dotColor(for: .disabled) == nil,
          "top-left dot maps built-in Xray running/starting/failed/disabled states")
    transportDot.xrayState = .disabled
    check(transportDot.isHidden, "disabled Xray keeps the top-left dot hidden")
    transportDot.xrayState = .running
    check(!transportDot.isHidden, "running Xray shows the green top-left dot")
    menuDelegate.rebuildMenu(status: nil)
    menuDelegate.rebuildMenu(status: try? JSONDecoder().decode(TSStatus.self, from: fixture))
    check(menuDelegate.statusItem.menu === persistentMenu && menuDelegate.statusMenu === persistentMenu,
          "menu refresh repopulates the same NSMenu in place without reassigning statusItem.menu")
    check(persistentMenu.items.contains { $0.title == "Open Tailbar" } &&
          persistentMenu.delegate === menuDelegate && !persistentMenu.autoenablesItems,
          "persistent status menu keeps delegate, manual enabling and repopulated actions")
    let openItem = persistentMenu.items.first { $0.title == "Open Tailbar" }
    let settingsItem = persistentMenu.items.first { $0.title == "Settings…" }
    check(openItem?.target === menuDelegate && openItem?.action == #selector(AppDelegate.showDashboard(_:)) &&
          settingsItem?.target === menuDelegate && settingsItem?.action == #selector(AppDelegate.showSettingsWindow(_:)),
          "status menu items keep explicit target/action wiring")
    menuDelegate.trackingMenu = true
    let itemCountWhileTracking = persistentMenu.items.count
    let firstItemWhileTracking = persistentMenu.items.first
    menuDelegate.rebuildMenu(status: nil)
    check(persistentMenu.items.count == itemCountWhileTracking &&
          persistentMenu.items.first === firstItemWhileTracking,
          "status menu is not mutated while menu tracking is active")
    check(menuDelegate.liveTailbarHeader?.subtitleValue == "Starting service…" &&
          menuDelegate.liveTailbarHeader?.toggleOn == false,
          "open status menu updates Tailbar header state live without closing")
    menuDelegate.rebuildMenu(status: try? JSONDecoder().decode(TSStatus.self, from: fixture))
    check(menuDelegate.liveTailbarHeader?.subtitleValue == "Connected" &&
          menuDelegate.liveTailbarHeader?.toggleOn == true &&
          menuDelegate.liveExitNodeHeader?.subtitleValue == "Active · demo-exit" &&
          menuDelegate.liveExitNodeHeader?.toggleOn == true,
          "open status menu transitions live from Starting/Updating to Connected and Active Exit Node")
    menuDelegate.trackingMenu = false
    menuDelegate.menuNeedsUpdate(persistentMenu)
    check(menuDelegate.statusItem.menu === persistentMenu &&
          persistentMenu.items.contains { $0.title == "Open Tailbar" },
          "menuNeedsUpdate repopulates the attached status menu in place")

    let decodedFixture = try? JSONDecoder().decode(TSStatus.self, from: fixture)
    let resolvedActiveExit = resolveQuickExitNode(status: decodedFixture, preferredTarget: nil)
    check(resolvedActiveExit?.name == "demo-exit" && resolvedActiveExit?.active == true && resolvedActiveExit?.online == true,
          "quick exit node resolves active exit node from status")
    let multiExitFixture = Data(#"{"BackendState":"Running","Peer":{"a":{"ID":"e1","HostName":"alpha","TailscaleIPs":["100.64.0.10"],"Online":true,"ExitNodeOption":true},"b":{"ID":"e2","HostName":"homelab","TailscaleIPs":["100.64.0.20"],"Online":true,"ExitNodeOption":true}}}"#.utf8)
    let decodedMultiExit = try? JSONDecoder().decode(TSStatus.self, from: multiExitFixture)
    check(resolveQuickExitNode(status: decodedMultiExit, preferredTarget: "100.64.0.20")?.name == "homelab",
          "quick exit node honors preferred/last-selected exit node target")
    check(resolveQuickExitNode(status: decodedMultiExit, preferredTarget: nil)?.name == "alpha",
          "quick exit node falls back to first online exit node when no preference is stored")
    let noExitFixture = Data(#"{"BackendState":"Running","Peer":{"a":{"ID":"p1","HostName":"laptop","TailscaleIPs":["100.64.0.10"],"Online":true,"ExitNodeOption":false}}}"#.utf8)
    check(resolveQuickExitNode(status: try? JSONDecoder().decode(TSStatus.self, from: noExitFixture), preferredTarget: nil) == nil,
          "quick exit node hides header toggle when tailnet has no exit nodes")
    let avatarImg = makeAccountAvatarImage(for: "Bradis")
    check(avatarImg.size == NSSize(width: 30, height: 30) && !avatarImg.isTemplate && avatarImg.tiffRepresentation != nil,
          "account avatar renders a 30x30 non-template circular CGImage")
    let acctTitle = makeAccountMenuAttributedTitle(primary: "misha150323@gmail.com", secondary: "misha150323@gmail.com")
    check(acctTitle.string == "misha150323@gmail.com\nmisha150323@gmail.com",
          "account menu item uses 2-line attributedTitle so macOS keeps item.image visible")

    let hideDockDefaultsSuite = "app.tailbar.tests.hideDock.\(UUID().uuidString)"
    let hideDockDefaults = UserDefaults(suiteName: hideDockDefaultsSuite)!
    defer { hideDockDefaults.removePersistentDomain(forName: hideDockDefaultsSuite) }
    check(preferredAcceptRoutes(in: hideDockDefaults) == true,
          "preferredAcceptRoutes defaults to true matching official Tailscale.app")
    setPreferredAcceptRoutes(false, in: hideDockDefaults)
    check(preferredAcceptRoutes(in: hideDockDefaults) == false,
          "explicit user opt-out of Use Tailscale subnets is persisted")
    let samplePrefs = TSPrefs(
        ExitNodeID: nil,
        ExitNodeAllowLANAccess: true,
        AdvertiseRoutes: nil,
        RouteAll: false,
        CorpDNS: false,
        ShieldsUp: true,
        WantRunning: true,
        LoggedOut: false
    )
    let atomicResetArgs = tailscaleUpResetArgs(prefs: samplePrefs, exitNodeTarget: "100.93.94.106", acceptRoutes: true)
    check(atomicResetArgs == [
        "up", "--reset", "--accept-routes=true",
        "--accept-dns=false", "--shields-up=true",
        "--exit-node=100.93.94.106", "--exit-node-allow-lan-access=true"
    ], "tailscaleUpResetArgs passes --accept-routes=true and preserved prefs atomically inside up --reset")
    let optedOutResetArgs = tailscaleUpResetArgs(prefs: samplePrefs, exitNodeTarget: nil, acceptRoutes: false)
    check(optedOutResetArgs.contains("--accept-routes=false") && !optedOutResetArgs.contains("--accept-routes=true"),
          "tailscaleUpResetArgs respects explicit user opt-out of subnet routes")
    check(TailbarPreferences.hideDockWhenClosed(in: hideDockDefaults),
          "hideDockWhenClosed defaults to true so the app stays accessory")
    TailbarPreferences.hideDockWhenClosedSet(false, in: hideDockDefaults)
    check(!TailbarPreferences.hideDockWhenClosed(in: hideDockDefaults),
          "hideDockWhenClosed explicitly persisted false is respected")
    check(desiredActivationPolicy(hideDockWhenClosed: true, hasVisibleWindow: true, hasWindowOnActiveSpace: true) == .regular,
          "Desktop Space with a visible window stays regular for Dock dot and app menu")
    check(desiredActivationPolicy(hideDockWhenClosed: true, hasVisibleWindow: true, hasWindowOnActiveSpace: false) == .accessory,
          "Full-screen Space where all Tailbar windows are on another Space stays accessory")
    check(desiredActivationPolicy(hideDockWhenClosed: true, hasVisibleWindow: false, hasWindowOnActiveSpace: false) == .accessory &&
          desiredActivationPolicy(hideDockWhenClosed: true, hasVisibleWindow: false, hasWindowOnActiveSpace: true) == .accessory,
          "All windows closed stays accessory when hideDockWhenClosed is true")
    check(desiredActivationPolicy(hideDockWhenClosed: false, hasVisibleWindow: false, hasWindowOnActiveSpace: false) == .regular &&
          desiredActivationPolicy(hideDockWhenClosed: false, hasVisibleWindow: true, hasWindowOnActiveSpace: false) == .regular,
          "hideDockWhenClosed false always stays regular")

    let toolbarButton = ToolbarIconButton(symbol: "ladybug", label: "Diagnostics", target: nil, action: nil)
    check(toolbarButton.intrinsicContentSize == NSSize(width: 28, height: 28) &&
          toolbarButton.frame.size == NSSize(width: 28, height: 28) && !toolbarButton.isBordered,
          "toolbar action buttons use 28 × 28 pt borderless hit targets")
    check(toolbarButton.image?.isTemplate == true &&
          toolbarButton.toolTip == "Diagnostics" &&
          toolbarButton.accessibilityLabel() == "Diagnostics",
          "toolbar action buttons expose template icon, tooltip and accessibility label")
    check(DashboardMetrics.listHorizontalPadding == 16 && DashboardMetrics.listBottomPadding == 14 &&
          DashboardMetrics.headerTopPadding == 20 && DashboardMetrics.detailsPadding == 20 &&
          DashboardMetrics.cardPadding == 14 && DashboardMetrics.listRowVerticalPadding == 6,
          "dashboard panes share consistent native padding metrics")

    let visibleScreen = NSRect(x: 0, y: 60, width: 1440, height: 815)
    let normalDashboardFrame = NSRect(x: 200, y: 200, width: 920, height: 560)
    check(DashboardController.clampedWindowFrame(normalDashboardFrame, visibleFrame: visibleScreen) == normalDashboardFrame,
          "normal dashboard frame inside visibleFrame is preserved unchanged")
    let wedgedFullscreenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let healedFullscreenFrame = DashboardController.clampedWindowFrame(wedgedFullscreenFrame, visibleFrame: visibleScreen)
    check(healedFullscreenFrame.size == DashboardController.defaultSize &&
          healedFullscreenFrame.maxY <= visibleScreen.maxY &&
          healedFullscreenFrame.minY >= visibleScreen.minY,
          "wedged fullscreen dashboard frame overlapping menu bar resets to centered default inside visibleFrame")
    let underMenuBarFrame = NSRect(x: 100, y: 400, width: 900, height: 520)
    let clampedMenuBarFrame = DashboardController.clampedWindowFrame(underMenuBarFrame, visibleFrame: visibleScreen)
    check(clampedMenuBarFrame.maxY == visibleScreen.maxY &&
          clampedMenuBarFrame.size == underMenuBarFrame.size,
          "dashboard frame partially overlapping the menu bar is clamped below visibleFrame.maxY")
    let offscreenFrame = NSRect(x: 2000, y: -400, width: 900, height: 520)
    let clampedOffscreen = DashboardController.clampedWindowFrame(offscreenFrame, visibleFrame: visibleScreen)
    check(clampedOffscreen.minX >= visibleScreen.minX && clampedOffscreen.maxX <= visibleScreen.maxX &&
          clampedOffscreen.minY >= visibleScreen.minY && clampedOffscreen.maxY <= visibleScreen.maxY,
          "off-screen dashboard frame is clamped back inside visibleFrame")

    check(SettingsWindowLayout.contentWidth == 600 &&
          SettingsWindowLayout.horizontalPadding == 24 &&
          SettingsWindowLayout.labelColumnWidth == 124 &&
          SettingsWindowLayout.fieldColumnOffset == 136,
          "settings window uses compact width, 24 pt insets and a 124 pt label column")
    check(SettingsWindowLayout.clampedContentHeight(100) == SettingsWindowLayout.minContentHeight &&
          SettingsWindowLayout.clampedContentHeight(400) == 400 &&
          SettingsWindowLayout.clampedContentHeight(2000) == SettingsWindowLayout.maxContentHeight,
          "settings window height clamps to snug min/max bounds")
    let oldSettingsFrame = NSRect(x: 120, y: 200, width: 600, height: 540)
    let resizedSettingsFrame = SettingsWindowLayout.framePreservingTopLeft(from: oldSettingsFrame,
                                                                           contentHeight: 380,
                                                                           chromeHeight: 72)
    check(resizedSettingsFrame.minX == oldSettingsFrame.minX &&
          resizedSettingsFrame.maxY == oldSettingsFrame.maxY &&
          resizedSettingsFrame.height == 452,
          "settings resize preserves the top-left origin as tab height changes")
    check(TailbarGlyph.connected == [3, 4, 5, 7],
          "connected glyph is the classic T: middle row plus bottom-centre dot")
    check(TailbarGlyph.frameCount == 16 &&
          (0..<TailbarGlyph.frameCount).allSatisfy { !TailbarGlyph.connectingFrame($0).isEmpty } &&
          TailbarGlyph.connectingFrames.contains(TailbarGlyph.connected),
          "every connecting frame in the 16-frame sequence shows crisp active dots and completes the T")
    check((0..<TailbarGlyph.frameCount).allSatisfy { frame in
        (0..<9).allSatisfy { idx in
            let alpha = TailbarGlyph.connectingAlpha(for: idx, frame: frame)
            return alpha == 1.0 || alpha == 0.35
        }
    }, "connecting animation uses crisp binary bright/dim dots like native Tailscale")
    let model = DashboardModel()
    model.status = try! JSONDecoder().decode(TSStatus.self, from: fixture)
    check(model.rows.count == 2 && model.rows.first?.isSelf == true, "device list includes this Mac first")
    check(model.groups == ["Test owner"], "device groups use actual owner names")
    check(model.exitName == "demo-exit", "sidebar resolves selected exit node")
    model.chooseSection("Exit Nodes")
    check(model.filtered.count == 1, "exit-node section excludes regular devices")
    model.selected = "exit1"
    check(model.selectedDevice?.name == "demo-exit", "selection opens matching details")
    model.query = "100.64.0.2"
    check(model.filtered.count == 1, "search matches IP addresses")
    model.query = "absent"
    check(model.filtered.isEmpty && model.selectedDevice == nil, "filtered selection does not show a stale detail panel")
    model.status?.backendState = "Stopped"
    check(model.rows.allSatisfy { !$0.online }, "cached devices are not presented as live while stopped")
    let toggle = ConnectionToggle()
    check(toggle.intrinsicContentSize == NSSize(width: 54, height: 24), "shared switch geometry is 54 × 24 pt")
    check(toggle.frame.size == toggle.intrinsicContentSize, "switch frame and intrinsic size agree")
    toggle.state = .on
    check(toggle.state == .on, "switch exposes its actual checked state")
    let directTransport = TransportStatus(xrayState: .disabled)
    check(directTransport.modeLabel == "Direct" && directTransport.statusLine == "Direct" &&
          directTransport.activeServerDisplay == "None",
          "Direct transport shows direct mode and no Xray server")
    let runningTransport = TransportStatus(xrayState: .running, activeServerName: "Tokyo")
    check(runningTransport.modeLabel == "Xray TUN" && runningTransport.statusLine == "Xray TUN · Running" &&
          runningTransport.activeServerDisplay == "Tokyo",
          "running built-in Xray transport shows Xray TUN and active server")
    let startingTransport = TransportStatus(xrayState: .starting, activeServerName: "Tokyo")
    let failedTransport = TransportStatus(xrayState: .failed, activeServerName: "Tokyo")
    check(startingTransport.statusLine == "Xray TUN · Starting…" &&
          failedTransport.statusLine == "Xray TUN · Failed",
          "built-in Xray transport exposes starting and failed states")
    let transportCopy = [TransportStatus.diagnosticsCardTitle,
                         directTransport.explanation,
                         runningTransport.explanation,
                         startingTransport.explanation,
                         failedTransport.explanation].joined(separator: " ").lowercased()
    check(!transportCopy.contains("10808") && !transportCopy.contains("local proxy") &&
          !transportCopy.contains("proxy :") && !transportCopy.contains("proxy port"),
          "Direct/Xray diagnostics copy has no local proxy references")
    let transportModel = DashboardModel()
    check(transportModel.transport.modeLabel == "Direct" && !transportModel.showTransportStatus,
          "Direct and healthy sidebar hides the transport pill")
    transportModel.xrayPresentation = XrayPresentation(state: .running, isOn: true,
                                                       helperReachable: true,
                                                       activeConfigName: "Tokyo")
    check(transportModel.transport.modeLabel == "Xray TUN" &&
          transportModel.transport.activeServerDisplay == "Tokyo" &&
          transportModel.showTransportStatus,
          "sidebar shows Xray TUN and active server when built-in Xray is running")
    let dotCenter = TransportDotView.topLeftDotCenter(in: NSRect(x: 0, y: 0, width: 18, height: 18))
    check(abs(dotCenter.x - 3.0) < 0.001 && abs(dotCenter.y - 15.0) < 0.001, "transport dot aligns with the glyph's top-left dot")
    let vpnIfconfig = "en0: flags=8863<UP> mtu 1500\n\tinet 192.0.2.10 netmask 0xffffff00\nutun5: flags=8051<UP> mtu 1280\n\tinet 100.64.0.1 --> 100.64.0.1\n"
    let vpnRoutes = """
    Routing tables

    Internet:
    Destination        Gateway            Flags               Netif Expire
    0/1                utun5              USc                 utun5
    default            192.0.2.1          UGScIg                en0
    128.0/1            utun5              USc                 utun5
    """
    check(splitDefaultRoutesPresent(netstat: vpnRoutes), "route helper /1 halves are detected")
    check(physicalDefaultRoutePresent(netstat: vpnRoutes), "scoped Wi-Fi default counts as a live uplink under a VPN")
    let asleepRoutes = "Destination        Gateway            Flags               Netif Expire\ndefault            link#22            UCSg                utun4\n"
    check(!physicalDefaultRoutePresent(netstat: asleepRoutes), "tunnel-only default is not a live uplink")
    check(!splitDefaultRoutesPresent(netstat: asleepRoutes), "no /1 halves after cleanup")
    model.status = try! JSONDecoder().decode(TSStatus.self, from: fixture)
    check(exitNodeTarget(of: model.status) == "100.64.0.2", "reconnect restores the exit node by its tailnet IP")
    let tailscaleDNS = "DNS configuration\n\nresolver #1\n  search domain[0] : example.invalid\n  nameserver[0] : 100.100.100.100\n  if_index : 18 (utun5)\n\nDNS configuration (for scoped queries)\n\nresolver #1\n  nameserver[0] : 192.0.2.1\n"
    check(primaryNameserver(scutilDNS: tailscaleDNS) == "100.100.100.100", "default resolver is read from the unscoped DNS section")
    check(liveInterfaces(ifconfig: vpnIfconfig) == ["en0", "utun5"], "interfaces with IPv4 addresses are live")
    check(diagnoseNetwork(netstat: vpnRoutes, ifconfig: vpnIfconfig, dns: tailscaleDNS, tailscaleState: "Running").isEmpty,
          "Tailscale exit node split routes with Tailscale DNS are healthy")
    let wifiOnly = "Destination        Gateway            Flags               Netif Expire\ndefault            192.0.2.1          UGScIg                en0\n"
    let wifiIfconfig = "en0: flags=8863<UP> mtu 1500\n\tinet 192.0.2.10 netmask 0xffffff00\n"
    check(diagnoseNetwork(netstat: wifiOnly, ifconfig: wifiIfconfig, dns: "", tailscaleState: "Stopped") == [.noPrimaryRoute],
          "Wi-Fi up with no default route is detected")
    let deadTunnel = "Destination        Gateway            Flags               Netif Expire\ndefault            link#30            UCSg                utun9\ndefault            192.0.2.1          UGScIg                en0\n"
    check(diagnoseNetwork(netstat: deadTunnel, ifconfig: wifiIfconfig, dns: "", tailscaleState: nil) == [.deadTunnelRoute("utun9")],
          "default route into a tunnel without an address is dead")
    let plainWiFi = "Destination        Gateway            Flags               Netif Expire\ndefault            192.0.2.1          UGScg                en0\n"
    let stoppedTailscaleDNS = "DNS configuration\n\nresolver #1\n  nameserver[0] : 100.100.100.100\n"
    check(diagnoseNetwork(netstat: plainWiFi, ifconfig: wifiIfconfig, dns: stoppedTailscaleDNS, tailscaleState: "Stopped") == [.staleTailscaleDNS],
          "Tailscale DNS left behind while stopped")
    check(diagnoseNetwork(netstat: plainWiFi, ifconfig: wifiIfconfig, dns: stoppedTailscaleDNS, tailscaleState: nil).isEmpty,
          "unknown Tailscale state never counts as stale DNS")
    let exitOnly = "Destination        Gateway            Flags               Netif Expire\n0/1                utun5              USc                 utun5\ndefault            192.0.2.1          UGScIg                en0\n128.0/1            utun5              USc                 utun5\n"
    check(diagnoseNetwork(netstat: exitOnly, ifconfig: vpnIfconfig, dns: "", tailscaleState: "Running").isEmpty,
          "live /1 halves stand in for a default route")
    let noIpWifi = "en0: flags=8863<UP> mtu 1500\n\tether aa:bb:cc:dd:ee:ff\n"
    check(!livePhysicalUplinkPresent(netstat: plainWiFi, ifconfig: noIpWifi),
          "stale default route on en0 without an IPv4 address is not a live uplink")
    check(livePhysicalUplinkPresent(netstat: plainWiFi, ifconfig: wifiIfconfig),
          "default route on en0 with an IPv4 address is a live uplink")
    check(autoRepairAction(for: [.noInternet], xrayTunnelActive: true) == .none,
          "transient noInternet alone never triggers automatic Wi-Fi restart")
    check(autoRepairAction(for: [.noInternet], xrayTunnelActive: false) == .none,
          "noInternet without broken routes/DNS is warning-only")
    check(autoRepairAction(for: [.exitNodeUnreachable], xrayTunnelActive: true) == .reconnectTailscale,
          "unreachable exit node reconnects Tailscale without toggling Wi-Fi")
    check(classifyFailedInternetProbe(tailscaleState: "Running", exitNodeTarget: "100.64.0.2") == .exitNodeUnreachable,
          "failed internet probe with Running Tailscale and an exit node is exitNodeUnreachable even if DISCO answered")
    check(classifyFailedInternetProbe(tailscaleState: "Running", exitNodeTarget: nil) == .noInternet,
          "failed internet probe without an exit node stays warning-only noInternet")
    check(classifyFailedInternetProbe(tailscaleState: "Stopped", exitNodeTarget: "100.64.0.2") == .noInternet,
          "failed internet probe while Tailscale is stopped is noInternet regardless of saved exit node")
    check(autoRepairAction(for: [.noPrimaryRoute], xrayTunnelActive: true) == .none,
          "automatic Wi-Fi restart does not fire while built-in Xray tunnel is active")
    check(autoRepairAction(for: [.noPrimaryRoute], xrayTunnelActive: false) == .repairNetwork,
          "missing default route with no active Xray tunnel triggers repair")
    check(autoRepairAction(for: [.conflictingTailscale("utun0")], xrayTunnelActive: false) == .none,
          "conflicting Tailscale client is warning-only")
    let officeDNS = "DNS configuration\n\nresolver #1\n  nameserver[0] : 10.1.30.1\n  if_index : 11 (en0)\n"
    check(diagnoseNetwork(netstat: vpnRoutes, ifconfig: vpnIfconfig, dns: officeDNS, tailscaleState: "Running",
                          exitNodeActive: true, corpDNSEnabled: true) == [.missingExitNodeDNS],
          "exit node active without 100.100.100.100 in scutil --dns is flagged as missingExitNodeDNS")
    check(diagnoseNetwork(netstat: vpnRoutes, ifconfig: vpnIfconfig, dns: tailscaleDNS, tailscaleState: "Running",
                          exitNodeActive: true, corpDNSEnabled: true).isEmpty,
          "exit node active with 100.100.100.100 in scutil --dns is healthy")
    check(diagnoseNetwork(netstat: vpnRoutes, ifconfig: vpnIfconfig, dns: officeDNS, tailscaleState: "Running",
                          exitNodeActive: true, corpDNSEnabled: false).isEmpty,
          "exit node with CorpDNS disabled does not flag missingExitNodeDNS")
    check(diagnoseNetwork(netstat: vpnRoutes, ifconfig: vpnIfconfig, dns: officeDNS, tailscaleState: "Running",
                          exitNodeActive: false, corpDNSEnabled: true).isEmpty,
          "normal Tailscale without exit node does not require 100.100.100.100 as primary resolver")
    check(autoRepairAction(for: [.missingExitNodeDNS], xrayTunnelActive: true) == .reconnectTailscale,
          "missingExitNodeDNS reconnects Tailscale without toggling Wi-Fi")
    check(competingTailscaleDaemonLabel(helperInstalled: true, activeBrewLabels: ["sh.brew.tailscale"]) == "sh.brew.tailscale",
          "detects competing Homebrew sh.brew.tailscale daemon alongside Tailbar helper")
    check(competingTailscaleDaemonLabel(helperInstalled: false, activeBrewLabels: ["sh.brew.tailscale"]) == nil,
          "does not flag Homebrew daemon when Tailbar helper is not installed")
    check(diagnoseNetwork(netstat: plainWiFi, ifconfig: wifiIfconfig, dns: officeDNS, tailscaleState: "Running",
                          competingBrewDaemon: "sh.brew.tailscale") == [.competingTailscaleDaemon("sh.brew.tailscale")],
          "reports competing Homebrew LaunchDaemon as a network diagnostic problem")
    check(autoRepairAction(for: [.competingTailscaleDaemon("sh.brew.tailscale")], xrayTunnelActive: false) == .none,
          "competing Homebrew daemon is warning-only")
    let helperRestartCmd = daemonRestartShellCommand(helperInstalled: true)
    check(helperRestartCmd == "launchctl kickstart -k system/app.tailbar.helperd" && !helperRestartCmd.contains("brew services"),
          "daemon restart with Tailbar helper kickstarts app.tailbar.helperd and never runs brew services")
    let brewRestartCmd = daemonRestartShellCommand(helperInstalled: false)
    check(brewRestartCmd.contains("system/sh.brew.tailscale") && brewRestartCmd.contains("system/homebrew.mxcl.tailscale"),
          "standalone Homebrew daemon restart checks both sh.brew.tailscale and homebrew.mxcl.tailscale")
    let dualTailscaleIfconfig = "en0: flags=8863<UP> mtu 1500\n\tinet 192.0.2.10 netmask 0xffffff00\nutun0: flags=8051<UP> mtu 1280\n\tinet 100.106.98.105 --> 100.106.98.105\nutun5: flags=8051<UP> mtu 1280\n\tinet 100.66.26.29 --> 100.66.26.29\n"
    check(conflictingTailscaleTunnel(ifconfig: dualTailscaleIfconfig, selfIPs: ["100.66.26.29"], tailscaleState: "Running") == "utun0",
          "detects second active Tailscale CGNAT tunnel alongside Homebrew tailscaled")
    check(conflictingTailscaleTunnel(ifconfig: dualTailscaleIfconfig, selfIPs: ["100.66.26.29"], tailscaleState: "Stopped") == "utun0",
          "detects another active Tailscale tunnel while Homebrew tailscaled is stopped")
    check(conflictingTailscaleTunnel(ifconfig: vpnIfconfig, selfIPs: ["100.64.0.1"], tailscaleState: "Running") == nil,
          "own Tailscale IP is not flagged as a conflict")
    check(normalizedTailscaleVersion("1.104.7-tcbc74fe48") == "1.104.7", "strips commit suffix from tailscaled version")
    check(normalizedTailscaleVersion("v1.106.4") == "1.106.4", "strips leading v from version")
    let brewJSON = #"{"formulae":[{"name":"tailscale","versions":{"stable":"1.106.4"},"installed":[{"version":"1.104.7"}],"outdated":true}]}"#
    let brewInfo = parseBrewTailscaleInfo(brewJSON)
    check(brewInfo?.installedVersion == "1.104.7" && brewInfo?.availableVersion == "1.106.4" && brewInfo?.outdated == true,
          "parses outdated Homebrew tailscale formula JSON")
    var updateState = DaemonUpdateState(runningVersion: "1.104.7", installedVersion: "1.104.7", availableVersion: "1.106.4", outdated: true, brewAvailable: true)
    check(updateState.canUpdate && updateState.menuUpdateTitle == "Update tailscaled (1.104.7 → 1.106.4)…",
          "exposes menu update action when Homebrew tailscale is outdated")
    updateState.installedVersion = "1.106.4"
    updateState.outdated = false
    check(updateState.needsDaemonRestart && updateState.canUpdate && updateState.menuUpdateTitle == "Restart tailscaled to apply v1.106.4…",
          "detects when disk binary is newer than running tailscaled daemon")
    updateState.runningVersion = "1.106.4"
    check(!updateState.needsDaemonRestart && !updateState.canUpdate && updateState.menuUpdateTitle == nil,
          "clears update action once running daemon matches installed version")
    let helperEnabled = helperPresentation(for: .enabled)
    check(helperEnabled.title == "Enabled" && helperEnabled.action == .openLoginItems &&
          helperEnabled.detail.contains("app.tailbar.helperd"),
          "helper enabled state exposes Login Items action and names the single daemon")
    let helperNotRunning = helperPresentation(for: .notRunning)
    check(helperNotRunning.title.contains("not running") && helperNotRunning.action == .openLoginItems,
          "helper not-running state points to Login Items & Extensions")
    let helperMissing = helperPresentation(for: .notInstalled)
    check(helperMissing.title == "Not installed" && helperMissing.action == nil &&
          helperMissing.detail.contains("install.sh"), "helper not-installed state explains installer requirement")
    let helperError = helperPresentation(for: .error("query failed"))
    check(helperError.title == "Error" && helperError.detail.contains("query failed"),
          "helper error state preserves the diagnostic message")
    let helperOutdated = helperPresentation(for: .outdated)
    check(helperOutdated.title == "Update required" && helperOutdated.action == .copyInstallCommand &&
          helperOutdated.detail.contains(tailbarHelperInstallCommand) && helperOutdated.detail.contains("DMG"),
          "outdated helper state explains DMG updates and offers the exact install command")
    check(helperActionTitle(.openLoginItems) == "Open Login Items & Extensions",
          "helper action button title is stable")
    check(helperActionTitle(.copyInstallCommand) == "Copy Update Command",
          "outdated helper action button copies the update command")
    let helperFixtureRoot = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("tailbar-helper-match-\(UUID().uuidString)")
    let helperFixtureBundle = helperFixtureRoot.appendingPathComponent("Tailbar.app")
    let helperFixtureInstalled = helperFixtureRoot.appendingPathComponent("installed")
    let fixtureFiles = FileManager.default
    do {
        let bundleHelperDir = helperFixtureBundle.appendingPathComponent("Contents/Library/HelperTools")
        let bundleWatchdogDir = helperFixtureBundle.appendingPathComponent("Contents/Resources/Helper")
        let installedWatchdogDir = helperFixtureInstalled.appendingPathComponent("Resources")
        try fixtureFiles.createDirectory(at: bundleHelperDir, withIntermediateDirectories: true)
        try fixtureFiles.createDirectory(at: bundleWatchdogDir, withIntermediateDirectories: true)
        try fixtureFiles.createDirectory(at: installedWatchdogDir, withIntermediateDirectories: true)
        try Data("helper-v1".utf8).write(to: bundleHelperDir.appendingPathComponent("TailbarHelper"))
        try Data("watchdog-v1".utf8).write(to: bundleWatchdogDir.appendingPathComponent("tailscale-watchdog.sh"))
        try Data("helper-v1".utf8).write(to: helperFixtureInstalled.appendingPathComponent("TailbarHelper"))
        try Data("watchdog-v1".utf8).write(to: installedWatchdogDir.appendingPathComponent("tailscale-watchdog.sh"))
        check(installedHelperMatchesBundle(bundlePath: helperFixtureBundle.path,
                                           installedPath: helperFixtureInstalled.path),
              "installed helper matches bundle when both files are identical")
        try Data("watchdog-v2".utf8).write(to: installedWatchdogDir.appendingPathComponent("tailscale-watchdog.sh"))
        check(!installedHelperMatchesBundle(bundlePath: helperFixtureBundle.path,
                                            installedPath: helperFixtureInstalled.path),
              "changed installed watchdog marks the helper outdated")
        try Data("watchdog-v1".utf8).write(to: installedWatchdogDir.appendingPathComponent("tailscale-watchdog.sh"))
        try Data("helper-v2".utf8).write(to: helperFixtureInstalled.appendingPathComponent("TailbarHelper"))
        check(!installedHelperMatchesBundle(bundlePath: helperFixtureBundle.path,
                                            installedPath: helperFixtureInstalled.path),
              "changed installed helper binary marks the helper outdated")
        try fixtureFiles.removeItem(at: helperFixtureInstalled.appendingPathComponent("TailbarHelper"))
        check(!installedHelperMatchesBundle(bundlePath: helperFixtureBundle.path,
                                            installedPath: helperFixtureInstalled.path),
              "missing installed helper binary does not match the bundle")
    } catch {
        check(false, "helper match fixtures: \(error)")
    }
    try? fixtureFiles.removeItem(at: helperFixtureRoot)

    let fixtureModel = DashboardModel()
    fixtureModel.status = try! JSONDecoder().decode(TSStatus.self, from: fixture)
    check(fixtureModel.activeExitDevice?.name == "demo-exit", "active exit node resolves to its device row")
    check(fixtureModel.recommendedExitDevice == nil, "no recommendation while an exit node is active")

    let addressEntries = deviceAddressEntries(dns: "mac.test.", ips: ["100.64.0.1", "fd7a::1"])
    check(addressEntries.map { $0.caption } == ["MagicDNS", "IPv4", "IPv6"],
          "addresses are ordered MagicDNS, IPv4, IPv6")
    check(addressEntries.map { $0.value } == ["mac.test", "100.64.0.1", "fd7a::1"],
          "MagicDNS trailing dot is trimmed for display and copying")
    check(osDisplayName("ios") == "iOS" && osDisplayName("macOS") == "macOS" && osDisplayName("") == "Unknown",
          "OS display names are human readable")

    check(SettingsTab.allCases.count == 4, "settings window has four preference tabs")
    check(SettingsTab.allCases.map(\.title) == ["General", "Xray", "Updates", "About"],
          "settings tabs have the expected titles")
    check(SettingsTab.allCases.map(\.symbolName) == ["slider.horizontal.3", "network", "arrow.down.circle", "info.circle"],
          "settings tabs use native SF Symbols")
    check(Set(SettingsTab.allCases.map(\.toolbarIdentifier)).count == 4,
          "settings toolbar identifiers are unique")
    check(aboutVersionLine(shortVersion: "0.10.6", build: "17") == "Version 0.10.6 (build 17)",
          "about version line includes version and build")
    check(aboutVersionLine(shortVersion: "0.10.6", build: "") == "Version 0.10.6",
          "about version line omits an empty build")
    check(aboutVersionLine(shortVersion: "", build: "") == "Version unknown",
          "about version line handles missing bundle metadata")
    check(tailbarRepositoryURL.absoluteString == "https://github.com/s1ttt/tailbar-macos",
          "about repository URL points at the project GitHub repository")

    check(diagnosticsTransportTone(TransportStatus(xrayState: .disabled)) == .neutral,
          "Direct transport is neutral in diagnostics")
    check(diagnosticsTransportTone(TransportStatus(xrayState: .running)) == .ok,
          "running built-in Xray transport is ok in diagnostics")
    check(diagnosticsTransportTone(TransportStatus(xrayState: .starting)) == .warning,
          "starting built-in Xray transport is a warning tone in diagnostics")
    check(diagnosticsTransportTone(TransportStatus(xrayState: .failed)) == .error,
          "failed built-in Xray transport is an error tone in diagnostics")
    check(diagnosticsHelperTone(.enabled) == .ok && diagnosticsHelperTone(.outdated) == .warning &&
          diagnosticsHelperTone(.notRunning) == .warning &&
          diagnosticsHelperTone(.notInstalled) == .neutral && diagnosticsHelperTone(.error("x")) == .error,
          "helper diagnostics tone maps every registration state")
    check(diagnosticsHealthTone(warnings: []) == .ok && diagnosticsHealthTone(warnings: ["w"]) == .warning,
          "tailscale health tone reflects reported warnings")
    runXraySelfTests()
    runXrayHelperSelfTests()
    runXrayNetworkSelfTests()
    runXrayUISelfTests()
    runXrayPingSelfTests()
    runAppUpdateSelfTests()
    print("Self-tests do not start the app UI, access the daemon, or modify VPN settings.")
}

func runXraySelfTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }
    func expectParseError(_ uri: String, _ expected: XrayParseError, _ message: String) {
        do {
            _ = try XrayParser.parseURI(uri)
            check(false, message)
        } catch let error as XrayParseError {
            check(error == expected, "\(message) (got: \(error))")
        } catch {
            check(false, "\(message) (unexpected error: \(error))")
        }
    }
    func expectConfigError(_ body: () throws -> Void, _ message: String) {
        do {
            try body()
            check(false, message)
        } catch is XrayConfigError {
            check(true, message)
        } catch {
            check(false, "\(message) (unexpected error: \(error))")
        }
    }

    let uuid = "11111111-2222-3333-4444-555555555555"
    let pbk = "SbVKOEMjK0sIlbwg4akyBg5mL5KZwwB-ed4eEE7A0Do"

    // MARK: URI parsing

    let vlessRealityURI = "vless://\(uuid)@example.com:443?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=\(pbk)&sid=abcd&spx=%2F&flow=xtls-rprx-vision&type=tcp#Reality%20node"
    let vlessReality = try! XrayParser.parseURI(vlessRealityURI)
    check(vlessReality.protocol == .vless && vlessReality.host == "example.com" && vlessReality.port == 443 &&
          vlessReality.userId == uuid && vlessReality.name == "Reality node",
          "VLESS+REALITY URI parses endpoint, id and percent-decoded name")
    check(vlessReality.security == .reality && vlessReality.flow == "xtls-rprx-vision" &&
          vlessReality.encryption == "none" && vlessReality.transport.type == .tcp,
          "VLESS+REALITY URI parses security, flow, encryption and transport")
    check(vlessReality.tls.serverName == "www.microsoft.com" && vlessReality.tls.fingerprint == "chrome" &&
          vlessReality.tls.publicKey == pbk && vlessReality.tls.shortId == "abcd" &&
          vlessReality.tls.spiderX == "/" && vlessReality.sourceURI == vlessRealityURI,
          "VLESS+REALITY URI parses sni/fp/pbk/sid/spx and keeps source URI")

    let vlessWSURI = "vless://\(uuid)@example.com:443?security=tls&sni=example.com&type=ws&host=ws.example.com&path=%2Fws%3Fed%3D2048&alpn=h2%2Chttp%2F1.1&allowInsecure=1&headerType=none#WS+Node"
    let vlessWS = try! XrayParser.parseURI(vlessWSURI)
    check(vlessWS.name == "WS Node" && vlessWS.security == .tls && vlessWS.transport.type == .ws &&
          vlessWS.transport.host == "ws.example.com" && vlessWS.transport.path == "/ws?ed=2048",
          "VLESS WS+TLS URI parses query percent-decoding, host/path and plus-decoded name")
    check(vlessWS.tls.alpn == ["h2", "http/1.1"] && vlessWS.tls.allowInsecure &&
          vlessWS.tls.serverName == "example.com",
          "VLESS WS+TLS URI parses alpn, sni and allowInsecure")

    let grpcProfile = try! XrayParser.parseURI("vless://\(uuid)@example.com:443?security=reality&sni=example.com&fp=firefox&pbk=\(pbk)&sid=0123456789abcdef&type=grpc&serviceName=grpcSvc&mode=multi#gRPC")
    let httpUpgradeProfile = try! XrayParser.parseURI("vless://\(uuid)@example.com:443?security=tls&sni=example.com&type=httpupgrade&host=example.com&path=%2Fup#HU")
    let xhttpProfile = try! XrayParser.parseURI("vless://\(uuid)@example.com:443?security=reality&sni=example.com&fp=chrome&pbk=\(pbk)&type=xhttp&host=example.com&path=%2Fx&mode=packet-up#XHTTP")
    check(grpcProfile.transport.type == .grpc && grpcProfile.transport.serviceName == "grpcSvc" &&
          grpcProfile.transport.mode == "multi" && grpcProfile.tls.fingerprint == "firefox",
          "gRPC URI parses serviceName and multi mode")
    check(httpUpgradeProfile.transport.type == .httpupgrade && httpUpgradeProfile.transport.path == "/up" &&
          httpUpgradeProfile.transport.host == "example.com",
          "HTTPUpgrade URI parses host and path")
    check(xhttpProfile.transport.type == .xhttp && xhttpProfile.transport.mode == "packet-up" &&
          xhttpProfile.transport.path == "/x" && xhttpProfile.security == .reality,
          "XHTTP URI parses mode, host/path and REALITY")

    let trojanURI = "trojan://p%40ss%3Aword@example.com:443?sni=example.com&type=ws&host=example.com&path=%2Ft&allowInsecure=1#Trojan%20Node"
    let trojan = try! XrayParser.parseURI(trojanURI)
    check(trojan.protocol == .trojan && trojan.password == "p@ss:word" && trojan.host == "example.com" &&
          trojan.port == 443 && trojan.name == "Trojan Node",
          "Trojan URI parses percent-decoded password and name")
    check(trojan.security == .tls && trojan.tls.serverName == "example.com" &&
          trojan.transport.type == .ws && trojan.transport.path == "/t" && trojan.tls.allowInsecure,
          "Trojan URI defaults to TLS and parses ws transport")

    let vmessJSON = "{\"v\":\"2\",\"ps\":\"VMess WS\",\"add\":\"example.com\",\"port\":\"443\",\"id\":\"\(uuid)\",\"aid\":\"2\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"example.com\",\"path\":\"/vm\",\"tls\":\"tls\",\"sni\":\"example.com\"}"
    let vmessBase64 = Data(vmessJSON.utf8).base64EncodedString()
    let vmess = try! XrayParser.parseURI("vmess://\(vmessBase64)")
    check(vmess.protocol == .vmess && vmess.name == "VMess WS" && vmess.host == "example.com" &&
          vmess.port == 443 && vmess.userId == uuid && vmess.alterId == 2 && vmess.encryption == "auto",
          "VMess base64 JSON parses profile, id, aid and cipher")
    check(vmess.transport.type == .ws && vmess.transport.path == "/vm" && vmess.transport.host == "example.com" &&
          vmess.security == .tls && vmess.tls.serverName == "example.com",
          "VMess base64 JSON parses WS+TLS transport settings")
    let vmessURLSafe = vmessBase64.replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    let vmess2JSON = "{\"v\":\"2\",\"ps\":\"URLSafe\",\"add\":\"example.org\",\"port\":8443,\"id\":\"\(uuid)\",\"aid\":0,\"scy\":\"chacha20-poly1305\",\"net\":\"tcp\",\"tls\":\"\"}"
    let vmess2Base64 = Data(vmess2JSON.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let vmess2 = try! XrayParser.parseURI("vmess://\(vmess2Base64)")
    check(vmess2.name == "URLSafe" && vmess2.host == "example.org" && vmess2.port == 8443 &&
          vmess2.encryption == "chacha20-poly1305" && vmess2.security == .none,
          "VMess URL-safe unpadded base64 and numeric port parse")
    let vmessUnpadded = try! XrayParser.parseURI("vmess://" + vmessURLSafe)
    check(vmessUnpadded.name == "VMess WS", "VMess URL-safe base64 variant parses")

    let ssUserInfo = Data("aes-256-gcm:p@ss:word".utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let ssSIP002 = try! XrayParser.parseURI("ss://\(ssUserInfo)@example.com:8388#SS%20Node")
    check(ssSIP002.protocol == .shadowsocks && ssSIP002.method == "aes-256-gcm" &&
          ssSIP002.password == "p@ss:word" && ssSIP002.host == "example.com" &&
          ssSIP002.port == 8388 && ssSIP002.name == "SS Node",
          "Shadowsocks SIP002 base64url userinfo parses method, password and name")
    let ssLegacyBase64 = Data("chacha20-poly1305:secret@example.com:443".utf8).base64EncodedString()
    let ssLegacy = try! XrayParser.parseURI("ss://\(ssLegacyBase64)#Legacy")
    check(ssLegacy.protocol == .shadowsocks && ssLegacy.method == "chacha20-poly1305" &&
          ssLegacy.password == "secret" && ssLegacy.host == "example.com" &&
          ssLegacy.port == 443 && ssLegacy.name == "Legacy",
          "Shadowsocks legacy base64 payload parses method, password and endpoint")

    let socksAuth = try! XrayParser.parseURI("socks5://user:p%40ss@example.com:1080#SOCKS%20Node")
    let socksPlain = try! XrayParser.parseURI("socks://example.com:1081")
    let httpProxy = try! XrayParser.parseURI("http://user:pass@proxy.example:8080#HTTP%20Proxy")
    check(socksAuth.protocol == .socks && socksAuth.username == "user" && socksAuth.password == "p@ss" &&
          socksAuth.port == 1080 && socksAuth.name == "SOCKS Node",
          "SOCKS5 URI parses credentials and endpoint")
    check(socksPlain.protocol == .socks && socksPlain.username == nil && socksPlain.password == nil &&
          socksPlain.port == 1081,
          "SOCKS alias works without credentials")
    check(httpProxy.protocol == .http && httpProxy.username == "user" && httpProxy.password == "pass" &&
          httpProxy.host == "proxy.example" && httpProxy.port == 8080 && httpProxy.name == "HTTP Proxy",
          "HTTP proxy URI parses credentials and endpoint")

    let hy2 = try! XrayParser.parseURI("hy2://secret@example.com:443?sni=example.com&insecure=1&obfs=salamander&obfs-password=obfspw&mport=20000-30000&alpn=h3#Hy2%20Node")
    check(hy2.protocol == .hysteria2 && hy2.password == "secret" && hy2.host == "example.com" &&
          hy2.port == 443 && hy2.name == "Hy2 Node" && hy2.security == .tls,
          "Hysteria2 hy2:// URI parses auth, endpoint and name")
    check(hy2.tls.serverName == "example.com" && hy2.tls.allowInsecure && hy2.tls.alpn == ["h3"],
          "Hysteria2 URI parses sni, insecure and alpn")
    check(hy2.hysteria2?.obfs == "salamander" && hy2.hysteria2?.obfsPassword == "obfspw" &&
          hy2.hysteria2?.portHopping == "20000-30000",
          "Hysteria2 URI parses obfs, obfs-password and mport")
    let hy2FullScheme = try! XrayParser.parseURI("hysteria2://secret@example.com:8443#Hy2")
    check(hy2FullScheme.protocol == .hysteria2 && hy2FullScheme.port == 8443 && hy2FullScheme.hysteria2 == nil,
          "hysteria2:// scheme parses without optional obfs")

    let ipv6Profile = try! XrayParser.parseURI("vless://\(uuid)@[2001:db8::1]:443/?security=none#IPv6")
    check(ipv6Profile.host == "2001:db8::1" && ipv6Profile.port == 443 && ipv6Profile.name == "IPv6",
          "IPv6 bracketed endpoint with trailing slash parses")

    // MARK: Subscription parsing

    let subHeaders = ["Subscription-UserInfo": "upload=100; download=250; total=1000; expire=1800000000"]
    let plainSubData = Data("""
    # comment line

    \(vlessRealityURI)
    not a valid URI
    trojan://p%40ss@example.com:443?sni=example.com#Trojan
    """.utf8)
    let plainSub = try! XrayParser.parseSubscription(data: plainSubData,
                                                     headers: subHeaders,
                                                     url: "https://sub.example.com/very-secret-token?x=1",
                                                     name: "Plain Sub",
                                                     id: "sub-1",
                                                     updateInterval: 3600,
                                                     tags: ["paid"])
    check(plainSub.profiles.count == 2 && plainSub.skippedEntries == 1 && plainSub.profiles[0].protocol == .vless &&
          plainSub.profiles[1].protocol == .trojan,
          "Plain-text subscription parses URI lines and skips garbage")
    check(plainSub.profiles.allSatisfy { $0.subscriptionID == "sub-1" && $0.tags == ["paid"] } &&
          plainSub.profiles[0].sourceURI == vlessRealityURI,
          "Subscription attaches id, tags and source URI to profiles")
    check(plainSub.userInfo?.upload == 100 && plainSub.userInfo?.download == 250 &&
          plainSub.userInfo?.total == 1000 && plainSub.userInfo?.expire == 1800000000 &&
          plainSub.userInfo?.used == 350 && plainSub.userInfo?.remaining == 650,
          "subscription-userinfo header parses upload/download/total/expire")
    check(plainSub.name == "Plain Sub" && plainSub.url == "https://sub.example.com/very-secret-token?x=1" &&
          plainSub.updateInterval == 3600 && plainSub.updatedAt != nil,
          "Subscription stores name, URL, interval and update timestamp")
    check(!String(describing: plainSub).contains("very-secret-token") &&
          plainSub.redactedURL.contains("sub.example.com") && !plainSub.redactedURL.contains("secret"),
          "Subscription description redacts secret URL path/query")
    check(!String(describing: plainSub.profiles[0]).contains(uuid) &&
          !String(describing: plainSub.profiles[1]).contains("p@ss"),
          "Profile description omits credentials")

    let uriLinesForBase64 = "\(vlessRealityURI)\n\(trojanURI)"
    let base64SubData = Data(uriLinesForBase64.utf8).base64EncodedString().data(using: .utf8)!
    let base64Sub = try! XrayParser.parseSubscription(data: base64SubData)
    check(base64Sub.profiles.count == 2 && base64Sub.profiles[0].protocol == .vless &&
          base64Sub.profiles[1].protocol == .trojan,
          "Standard base64 subscription decodes URI list")
    let urlSafeSubString = Data(uriLinesForBase64.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let urlSafeSub = try! XrayParser.parseSubscription(data: Data(urlSafeSubString.utf8))
    check(urlSafeSub.profiles.count == 2, "URL-safe unpadded base64 subscription decodes URI list")

    let fullJSON = "{\n  \"outbounds\": [{\"tag\": \"proxy\", \"protocol\": \"freedom\"}],\n  \"routing\": {\"rules\": []}\n}"
    let jsonSubData = Data(fullJSON.utf8)
    let jsonSub = try! XrayParser.parseSubscription(data: jsonSubData,
                                                     headers: ["subscription-userinfo": "upload=1; total=10"],
                                                     id: "json-sub")
    check(jsonSub.profiles.isEmpty && jsonSub.importedConfigs.count == 1 &&
          jsonSub.importedConfigs[0].isFullConfig && jsonSub.importedConfigs[0].rawJSON == fullJSON,
          "JSON subscription object is preserved as full-config pass-through")
    check(jsonSub.importedConfigs[0].subscriptionID == "json-sub" &&
          jsonSub.userInfo?.upload == 1 && jsonSub.userInfo?.total == 10,
          "JSON subscription carries metadata and subscription id")

    let importedArray = try! XrayParser.parseImportedJSON(Data("""
    [
      {"outbounds": [{"protocol": "freedom", "tag": "direct"}]},
      {"protocol": "vless", "remarks": "Profile JSON"}
    ]
    """.utf8), subscriptionID: "imp", tags: ["manual"])
    check(importedArray.count == 2 && importedArray[0].isFullConfig && !importedArray[1].isFullConfig &&
          importedArray[1].name == "Profile JSON" && importedArray.allSatisfy { $0.subscriptionID == "imp" && $0.tags == ["manual"] },
          "JSON array import keeps full configs and profile objects with metadata")
    check(!String(describing: importedArray[0]).contains("freedom"), "Imported config description omits raw JSON")

    let arrayJSONSub = try! XrayParser.parseSubscription(data: Data("[\"\(trojanURI)\"]".utf8))
    check(arrayJSONSub.profiles.count == 1 && arrayJSONSub.profiles[0].protocol == .trojan,
          "JSON array of URI strings parses as profiles")

    let userInfoParsed = XrayParser.parseSubscriptionUserInfo(" upload=7 ; download=8 ; total=20 ; expire=123 ")
    check(userInfoParsed?.upload == 7 && userInfoParsed?.download == 8 && userInfoParsed?.total == 20 &&
          userInfoParsed?.expire == 123 && userInfoParsed?.expiresAt != nil,
          "subscription-userinfo tolerates whitespace")
    check(XrayParser.parseSubscriptionUserInfo("upload=5")?.upload == 5 &&
          XrayParser.parseSubscriptionUserInfo("upload=5")?.total == nil,
          "subscription-userinfo accepts partial metadata")
    check(XrayParser.parseSubscriptionUserInfo("foo=bar; expire=bad") == nil &&
          XrayParser.parseSubscriptionUserInfo(headers: [:]) == nil,
          "subscription-userinfo ignores unknown or malformed fields")

    // MARK: Config generation

    let tunOptions = XrayBuildOptions(tun: XrayTUNSettings(name: "utun10"))
    let vlessConfigData = try! XrayConfigBuilder.build(profile: vlessReality, options: tunOptions)
    let vlessRoot = (try! JSONSerialization.jsonObject(with: vlessConfigData)) as! [String: Any]
    check((vlessRoot["log"] as? [String: Any])?["loglevel"] as? String == "warning",
          "Generated config has log section")
    let tunInbounds = vlessRoot["inbounds"] as? [[String: Any]] ?? []
    let tunSettings = tunInbounds.first?["settings"] as? [String: Any] ?? [:]
    check(tunInbounds.count == 1 && tunInbounds.first?["protocol"] as? String == "tun" &&
          tunInbounds.first?["tag"] as? String == "tun-in",
          "TUN mode generates protocol=tun inbound")
    check(tunSettings["name"] as? String == "utun10" && tunSettings["mtu"] as? Int == 1500 &&
          (tunSettings["gateway"] as? [String])?.first == "172.19.0.1/30" &&
          (tunSettings["autoSystemRoutingTable"] as? [String]) == ["0.0.0.0/0", "::/0"] &&
          tunSettings["autoOutboundsInterface"] as? String == "auto",
          "TUN inbound has utun name, MTU, distinct gateway, auto routes and outbound interface")
    let tunSniffing = tunInbounds.first?["sniffing"] as? [String: Any] ?? [:]
    check(tunSniffing["enabled"] as? Bool == true &&
          ((tunSniffing["destOverride"] as? [String]) ?? []).contains("http"),
          "TUN inbound enables protocol sniffing")

    let vlessOutbounds = vlessRoot["outbounds"] as? [[String: Any]] ?? []
    let proxyOutbound = vlessOutbounds.first { ($0["tag"] as? String) == "proxy" } ?? [:]
    let proxySettings = proxyOutbound["settings"] as? [String: Any] ?? [:]
    let vnext = (proxySettings["vnext"] as? [[String: Any]])?.first ?? [:]
    let vlessUsers = vnext["users"] as? [[String: Any]] ?? []
    check(vlessOutbounds.count == 4 &&
          vlessOutbounds.map { $0["tag"] as? String ?? "" } == ["proxy", "direct", "block", "dns-out"],
          "Config has proxy, freedom, blackhole and dns outbounds")
    check(proxyOutbound["protocol"] as? String == "vless" && vnext["address"] as? String == "example.com" &&
          vnext["port"] as? Int == 443 && vlessUsers.first?["id"] as? String == uuid &&
          vlessUsers.first?["flow"] as? String == "xtls-rprx-vision" &&
          vlessUsers.first?["encryption"] as? String == "none",
          "VLESS outbound serializes vnext, id, flow and encryption")
    let vlessStream = proxyOutbound["streamSettings"] as? [String: Any] ?? [:]
    let realitySettings = vlessStream["realitySettings"] as? [String: Any] ?? [:]
    check(vlessStream["network"] as? String == "tcp" && vlessStream["security"] as? String == "reality" &&
          realitySettings["serverName"] as? String == "www.microsoft.com" &&
          realitySettings["fingerprint"] as? String == "chrome" &&
          realitySettings["publicKey"] as? String == pbk &&
          realitySettings["shortId"] as? String == "abcd" &&
          realitySettings["spiderX"] as? String == "/",
          "VLESS+REALITY outbound serializes realitySettings with pbk/sid/spx")

    let vlessRouting = vlessRoot["routing"] as? [String: Any] ?? [:]
    let vlessRules = vlessRouting["rules"] as? [[String: Any]] ?? []
    let tailnetRule = vlessRules.first { ($0["ruleTag"] as? String) == "tailnet-direct" }
    check(tailnetRule?["outboundTag"] as? String == "direct" &&
          ((tailnetRule?["ip"] as? [String]) ?? []).contains("100.64.0.0/10"),
          "TUN routing excludes tailnet 100.64.0.0/10 to direct outbound")
    check(vlessRules.contains { ($0["outboundTag"] as? String) == "block" &&
          (($0["domain"] as? [String]) ?? []).contains("geosite:category-ads-all") } &&
          vlessRules.contains { ($0["outboundTag"] as? String) == "direct" &&
          (($0["domain"] as? [String]) ?? []).contains("geosite:private") } &&
          vlessRules.contains { ($0["outboundTag"] as? String) == "direct" &&
          (($0["ip"] as? [String]) ?? []).contains("geoip:private") },
          "Routing rules serializes block/geoip/geosite/direct lists")
    check(vlessRules.contains { (($0["inboundTag"] as? [String]) ?? []).contains("dns-remote") &&
          ($0["outboundTag"] as? String) == "proxy" } &&
          vlessRules.contains { (($0["inboundTag"] as? [String]) ?? []).contains("dns-direct") &&
          ($0["outboundTag"] as? String) == "direct" },
          "DNS servers route through proxy/direct via inbound tags")
    check(vlessRules.contains { ($0["port"] as? String) == "53" && ($0["outboundTag"] as? String) == "dns-out" &&
          (($0["inboundTag"] as? [String]) ?? []).contains("tun-in") },
          "TUN port 53 traffic is hijacked to dns-out")
    let lastRule = vlessRules.last
    check(lastRule?["outboundTag"] as? String == "proxy" && lastRule?["network"] as? String == "tcp,udp",
          "Routing ends with a valid proxy catch-all rule")
    check(vlessRouting["domainStrategy"] as? String == "IPIfNonMatch",
          "Routing sets default domainStrategy")

    let dnsObject = vlessRoot["dns"] as? [String: Any] ?? [:]
    let dnsServers = dnsObject["servers"] as? [[String: Any]] ?? []
    check(dnsServers.count == 2 &&
          dnsServers[0]["address"] as? String == "https://1.1.1.1/dns-query" &&
          dnsServers[0]["tag"] as? String == "dns-remote" &&
          dnsServers[1]["address"] as? String == "https://dns.alidns.com/dns-query" &&
          dnsServers[1]["tag"] as? String == "dns-direct" &&
          dnsObject["queryStrategy"] as? String == "UseIP",
          "DNS block contains remote/domestic DoH servers with tags and query strategy")

    let compact = try! XrayConfigBuilder.compactJSON(from: vlessConfigData)
    check(!compact.contains("\n") && (try? JSONSerialization.jsonObject(with: Data(compact.utf8))) != nil &&
          compact.contains("\"protocol\":\"vless\""),
          "compactJSON returns valid single-line JSON")
    let vlessString = try! XrayConfigBuilder.buildString(profile: vlessReality, options: tunOptions)
    check(vlessString.contains("\n") && (try? JSONSerialization.jsonObject(with: Data(vlessString.utf8))) != nil,
          "buildString returns pretty valid JSON")

    let hy2ConfigData = try! XrayConfigBuilder.build(profile: hy2, options: XrayBuildOptions())
    let hy2Root = (try! JSONSerialization.jsonObject(with: hy2ConfigData)) as! [String: Any]
    let hy2Proxy = (hy2Root["outbounds"] as? [[String: Any]])?.first ?? [:]
    let hy2Settings = hy2Proxy["settings"] as? [String: Any] ?? [:]
    let hy2Stream = hy2Proxy["streamSettings"] as? [String: Any] ?? [:]
    let hy2TLS = hy2Stream["tlsSettings"] as? [String: Any] ?? [:]
    let hy2StreamSettings = hy2Stream["hysteriaSettings"] as? [String: Any] ?? [:]
    check(hy2Proxy["protocol"] as? String == "hysteria" && hy2Settings["version"] as? Int == 2 &&
          hy2Settings["address"] as? String == "example.com" && hy2Settings["port"] as? Int == 443,
          "Hysteria2 outbound uses protocol=hysteria and version 2 endpoint settings")
    check(hy2Stream["network"] as? String == "hysteria" && hy2Stream["security"] as? String == "tls" &&
          (hy2TLS["alpn"] as? [String]) == ["h3"] && hy2TLS["serverName"] as? String == "example.com" &&
          hy2TLS["allowInsecure"] == nil,
          "Hysteria2 stream is QUIC TLS with h3 ALPN and no removed allowInsecure field")
    check(hy2StreamSettings["version"] as? Int == 2 && hy2StreamSettings["auth"] as? String == "secret",
          "Hysteria2 auth password is serialized in hysteriaSettings")
    let hy2Masks = ((hy2Stream["finalmask"] as? [String: Any])?["udp"] as? [[String: Any]]) ?? []
    check(hy2Masks.count == 2 &&
          hy2Masks[0]["type"] as? String == "salamander" &&
          (hy2Masks[0]["settings"] as? [String: Any])?["password"] as? String == "obfspw" &&
          hy2Masks[1]["type"] as? String == "udphop" &&
          (hy2Masks[1]["settings"] as? [String: Any])?["remotePorts"] as? String == "20000-30000",
          "Hysteria2 obfs and mport serialize to finalmask udp masks")

    // Build every transport and protocol variant
    let wsConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: vlessWS))) as! [String: Any]
    let wsStream = ((wsConfig["outbounds"] as? [[String: Any]])?.first?["streamSettings"]) as? [String: Any] ?? [:]
    let wsSettings = wsStream["wsSettings"] as? [String: Any] ?? [:]
    let wsTLS = wsStream["tlsSettings"] as? [String: Any] ?? [:]
    check(wsStream["network"] as? String == "ws" && wsSettings["path"] as? String == "/ws?ed=2048" &&
          wsSettings["host"] as? String == "ws.example.com" &&
          (wsTLS["alpn"] as? [String]) == ["h2", "http/1.1"] && wsTLS["allowInsecure"] == nil,
          "VLESS WS+TLS config serializes wsSettings and tlsSettings")
    let grpcConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: grpcProfile))) as! [String: Any]
    let grpcStream = ((grpcConfig["outbounds"] as? [[String: Any]])?.first?["streamSettings"]) as? [String: Any] ?? [:]
    let grpcSettings = grpcStream["grpcSettings"] as? [String: Any] ?? [:]
    check(grpcStream["network"] as? String == "grpc" && grpcSettings["serviceName"] as? String == "grpcSvc" &&
          grpcSettings["multiMode"] as? Bool == true &&
          (grpcStream["realitySettings"] as? [String: Any])?["fingerprint"] as? String == "firefox",
          "gRPC+REALITY config serializes serviceName, multiMode and reality")
    let huConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: httpUpgradeProfile))) as! [String: Any]
    let huStream = ((huConfig["outbounds"] as? [[String: Any]])?.first?["streamSettings"]) as? [String: Any] ?? [:]
    check(huStream["network"] as? String == "httpupgrade" &&
          (huStream["httpupgradeSettings"] as? [String: Any])?["path"] as? String == "/up",
          "HTTPUpgrade config serializes httpupgradeSettings")
    let xhttpConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: xhttpProfile))) as! [String: Any]
    let xhttpStream = ((xhttpConfig["outbounds"] as? [[String: Any]])?.first?["streamSettings"]) as? [String: Any] ?? [:]
    let xhttpSettings = xhttpStream["xhttpSettings"] as? [String: Any] ?? [:]
    check(xhttpStream["network"] as? String == "xhttp" && xhttpSettings["mode"] as? String == "packet-up" &&
          xhttpSettings["path"] as? String == "/x" && xhttpSettings["host"] as? String == "example.com",
          "XHTTP config serializes xhttpSettings and mode")
    let tcpHTTPProfile = try! XrayParser.parseURI("vless://\(uuid)@example.com:443?security=tls&sni=example.com&type=tcp&headerType=http&host=example.com&path=%2F#TCPHTTP")
    let tcpHTTPConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: tcpHTTPProfile))) as! [String: Any]
    let tcpHTTPStream = ((tcpHTTPConfig["outbounds"] as? [[String: Any]])?.first?["streamSettings"]) as? [String: Any] ?? [:]
    let tcpHeader = (tcpHTTPStream["tcpSettings"] as? [String: Any])?["header"] as? [String: Any] ?? [:]
    check(tcpHTTPStream["network"] as? String == "tcp" && tcpHeader["type"] as? String == "http" &&
          ((tcpHeader["request"] as? [String: Any])?["path"] as? [String]) == ["/"],
          "TCP HTTP obfuscation config serializes tcpSettings header")

    let vmessConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: vmess))) as! [String: Any]
    let vmessProxy = (vmessConfig["outbounds"] as? [[String: Any]])?.first ?? [:]
    let vmessUser = (((vmessProxy["settings"] as? [String: Any])?["vnext"] as? [[String: Any]])?.first?["users"] as? [[String: Any]])?.first ?? [:]
    check(vmessProxy["protocol"] as? String == "vmess" && vmessUser["id"] as? String == uuid &&
          vmessUser["security"] as? String == "auto" && vmessUser["alterId"] as? Int == 2,
          "VMess outbound serializes id, cipher and alterId")

    let trojanConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: trojan))) as! [String: Any]
    let trojanProxy = (trojanConfig["outbounds"] as? [[String: Any]])?.first ?? [:]
    let trojanServer = ((trojanProxy["settings"] as? [String: Any])?["servers"] as? [[String: Any]])?.first ?? [:]
    check(trojanProxy["protocol"] as? String == "trojan" && trojanServer["password"] as? String == "p@ss:word" &&
          trojanServer["port"] as? Int == 443,
          "Trojan outbound serializes password server settings")

    let ssConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: ssSIP002))) as! [String: Any]
    let ssProxy = (ssConfig["outbounds"] as? [[String: Any]])?.first ?? [:]
    let ssServer = ((ssProxy["settings"] as? [String: Any])?["servers"] as? [[String: Any]])?.first ?? [:]
    check(ssProxy["protocol"] as? String == "shadowsocks" && ssServer["method"] as? String == "aes-256-gcm" &&
          ssServer["password"] as? String == "p@ss:word",
          "Shadowsocks outbound serializes method and password")

    let socksConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: socksAuth))) as! [String: Any]
    let socksProxy = (socksConfig["outbounds"] as? [[String: Any]])?.first ?? [:]
    let socksServer = ((socksProxy["settings"] as? [String: Any])?["servers"] as? [[String: Any]])?.first ?? [:]
    let socksUser = (socksServer["users"] as? [[String: Any]])?.first ?? [:]
    check(socksProxy["protocol"] as? String == "socks" && socksServer["address"] as? String == "example.com" &&
          socksServer["port"] as? Int == 1080 && socksUser["user"] as? String == "user" &&
          socksUser["pass"] as? String == "p@ss",
          "SOCKS outbound serializes address, port and credentials")
    let httpConfig = (try! JSONSerialization.jsonObject(with: XrayConfigBuilder.build(profile: httpProxy))) as! [String: Any]
    let httpOut = (httpConfig["outbounds"] as? [[String: Any]])?.first ?? [:]
    let httpServer = ((httpOut["settings"] as? [String: Any])?["servers"] as? [[String: Any]])?.first ?? [:]
    let httpUser = (httpServer["users"] as? [[String: Any]])?.first ?? [:]
    check(httpOut["protocol"] as? String == "http" && httpServer["address"] as? String == "proxy.example" &&
          httpServer["port"] as? Int == 8080 && httpUser["user"] as? String == "user" &&
          httpUser["pass"] as? String == "pass",
          "HTTP outbound serializes address, port and credentials")

    // Proxy inbound mode
    let proxyOptions = XrayBuildOptions(inboundMode: .proxy,
                                        proxy: XrayProxyInboundSettings(socksPort: 20808, httpPort: 20809))
    let proxyInboundData = try! XrayConfigBuilder.build(profile: vlessReality, options: proxyOptions)
    let proxyRoot = (try! JSONSerialization.jsonObject(with: proxyInboundData)) as! [String: Any]
    let proxyInbounds = proxyRoot["inbounds"] as? [[String: Any]] ?? []
    check(proxyInbounds.count == 2 &&
          proxyInbounds[0]["tag"] as? String == "socks-in" &&
          proxyInbounds[0]["protocol"] as? String == "socks" &&
          proxyInbounds[0]["listen"] as? String == "127.0.0.1" &&
          proxyInbounds[0]["port"] as? Int == 20808 &&
          (proxyInbounds[0]["settings"] as? [String: Any])?["udp"] as? Bool == true,
          "Proxy mode generates local SOCKS inbound on 127.0.0.1")
    check(proxyInbounds[1]["tag"] as? String == "http-in" &&
          proxyInbounds[1]["protocol"] as? String == "http" &&
          proxyInbounds[1]["listen"] as? String == "127.0.0.1" &&
          proxyInbounds[1]["port"] as? Int == 20809,
          "Proxy mode generates local HTTP inbound on 127.0.0.1")
    let proxyRules = proxyRoot["routing"] as? [String: Any]
    let proxyRuleList = proxyRules?["rules"] as? [[String: Any]] ?? []
    check(!proxyRuleList.contains { ($0["outboundTag"] as? String) == "dns-out" },
          "Proxy mode does not add the TUN DNS hijack rule")

    // Custom routing + DNS/FakeDNS
    var customOptions = XrayBuildOptions()
    customOptions.tun.excludeTailnet = false
    customOptions.routing = XrayRoutingConfig(
        directDomains: ["geosite:cn", "domain:example.org"],
        directIPs: ["geoip:cn", "10.0.0.0/8"],
        proxyDomains: ["geosite:geolocation-!cn"],
        proxyIPs: ["8.8.8.8/32"],
        blockDomains: ["geosite:category-ads-all", "domain:ads.example"],
        blockIPs: ["203.0.113.0/24"],
        rules: [XrayRoutingRule(action: .direct, domains: ["domain:lan"], ports: ["80"], ruleTag: "lan-direct")],
        domainStrategy: .asIs
    )
    customOptions.dns = XrayDNSConfig(
        remoteServers: ["https://dns.google/dns-query"],
        directServers: ["https://1.1.1.1/dns-query"],
        remoteDomains: ["geosite:geolocation-!cn"],
        remoteExpectedIPs: ["geoip:!cn"],
        directDomains: ["geosite:cn"],
        directExpectedIPs: ["geoip:cn"],
        hosts: ["router.local": ["192.168.1.1"]],
        queryStrategy: "UseIPv4",
        enableFakeDNS: true,
        fakeDNSPool: "198.19.0.0/16",
        fakeDNSPoolSize: 32768
    )
    let customData = try! XrayConfigBuilder.build(profile: vlessReality, options: customOptions)
    let customRoot = (try! JSONSerialization.jsonObject(with: customData)) as! [String: Any]
    let customDNS = customRoot["dns"] as? [String: Any] ?? [:]
    let customServers = customDNS["servers"] as? [Any] ?? []
    let customRouting = customRoot["routing"] as? [String: Any] ?? [:]
    let customRules = customRouting["rules"] as? [[String: Any]] ?? []
    let customFakeDNS = customRoot["fakeDns"] as? [String: Any] ?? [:]
    check(customServers.first as? String == "fakedns" && customServers.count == 3 &&
          customDNS["queryStrategy"] as? String == "UseIPv4" &&
          (customDNS["hosts"] as? [String: [String]])?["router.local"] == ["192.168.1.1"],
          "Custom DNS serializes FakeDNS, hosts and query strategy")
    check(customFakeDNS["ipPool"] as? String == "198.19.0.0/16" &&
          customFakeDNS["poolSize"] as? Int == 32768,
          "FakeDNS top-level block uses the configured pool")
    let customTunSniffing = ((customRoot["inbounds"] as? [[String: Any]])?.first?["sniffing"]) as? [String: Any] ?? [:]
    check((customTunSniffing["destOverride"] as? [String]) == ["fakedns+others"],
          "FakeDNS switches sniffing destOverride to fakedns+others")
    check(customRouting["domainStrategy"] as? String == "AsIs" &&
          !customRules.contains { ($0["ruleTag"] as? String) == "tailnet-direct" },
          "Custom domainStrategy applies and excludeTailnet=false omits tailnet rule")
    check(customRules.contains { ($0["outboundTag"] as? String) == "direct" &&
          (($0["domain"] as? [String]) ?? []).contains("geosite:cn") } &&
          customRules.contains { ($0["outboundTag"] as? String) == "direct" &&
          (($0["ip"] as? [String]) ?? []).contains("10.0.0.0/8") } &&
          customRules.contains { ($0["outboundTag"] as? String) == "block" &&
          (($0["ip"] as? [String]) ?? []).contains("203.0.113.0/24") } &&
          customRules.contains { ($0["outboundTag"] as? String) == "proxy" &&
          (($0["domain"] as? [String]) ?? []).contains("geosite:geolocation-!cn") } &&
          customRules.contains { ($0["ruleTag"] as? String) == "lan-direct" && ($0["port"] as? String) == "80" },
          "Custom routing serializes direct/proxy/block domain/ip/geosite/geoip rules and custom rules")
    let customCompact = try! XrayConfigBuilder.compactJSON(from: customData)
    check(!customCompact.contains("\n") && (try? JSONSerialization.jsonObject(with: Data(customCompact.utf8))) != nil,
          "Custom DNS/routing config is valid compact JSON")

    // Pass-through import
    let importedRaw = "{\"outbounds\":[{\"tag\":\"proxy\",\"protocol\":\"freedom\"}],\"routing\":{\"rules\":[]}}"
    let imported = try! XrayParser.parseImportedJSON(Data(importedRaw.utf8))[0]
    let passThrough = try! XrayConfigBuilder.build(importedConfig: imported)
    check(String(data: passThrough, encoding: .utf8) == importedRaw &&
          (try! XrayConfigBuilder.buildString(importedConfig: imported)) == importedRaw,
          "Imported full config passes through unchanged")

    // MARK: Errors

    expectParseError("", .emptyInput, "Empty URI throws typed error")
    expectParseError("not-a-uri", .malformedURI("missing scheme separator"), "Missing scheme separator throws typed error")
    expectParseError("ftp://example.com:21", .unsupportedScheme("ftp"), "Unsupported scheme throws typed error")
    expectParseError("vless://\(uuid)@example.com", .missingField("port"), "Missing port throws typed error")
    expectParseError("vless://\(uuid)@example.com:99999", .invalidPort, "Out-of-range port throws typed error")
    expectParseError("vless://@example.com:443", .missingField("id"), "VLESS without id throws typed error")
    expectParseError("hysteria2://example.com:443", .missingField("password"), "Hysteria2 without auth throws typed error")
    expectParseError("vless://\(uuid)@example.com:443?security=reality", .missingField("pbk"), "REALITY without pbk throws typed error")
    expectParseError("vless://\(uuid)@example.com:443?type=kcp", .unsupportedTransport("kcp"), "Unsupported transport throws typed error")
    expectParseError("vless://\(uuid)@example.com:443?security=unknown", .unsupportedSecurity("unknown"), "Unsupported security throws typed error")
    expectParseError("vmess://!!!notbase64!!!", .invalidBase64, "Invalid VMess base64 throws typed error")
    let badVMessJSON = Data("not json".utf8).base64EncodedString()
    expectParseError("vmess://\(badVMessJSON)", .invalidJSON("VMess payload is not valid JSON"), "Invalid VMess JSON throws typed error")
    expectParseError("ss://notvalidbase64", .invalidBase64, "Unsupported legacy Shadowsocks payload throws typed error")
    do {
        _ = try XrayParser.parseSubscription(data: Data("   \n".utf8))
        check(false, "Empty subscription throws")
    } catch let error as XrayParseError {
        check(error == .subscriptionEmpty, "Empty subscription throws subscriptionEmpty")
    } catch { check(false, "Empty subscription unexpected error") }
    do {
        _ = try XrayParser.parseSubscription(data: Data("garbage line\nanother junk".utf8))
        check(false, "Garbage subscription throws")
    } catch let error as XrayParseError {
        check(error == .noValidEntries, "Garbage subscription throws noValidEntries")
    } catch { check(false, "Garbage subscription unexpected error") }
    do {
        _ = try XrayParser.parseImportedJSON(Data("{}".utf8))
        check(false, "Empty JSON object import throws")
    } catch let error as XrayParseError {
        check(error == .invalidJSON("empty config object"), "Empty JSON object import throws typed error")
    } catch { check(false, "Empty JSON object import unexpected error") }
    do {
        _ = try XrayParser.parseImportedJSON(Data("{\"outbounds\":\"bad\"}".utf8))
        check(false, "Non-array outbounds import throws")
    } catch let error as XrayParseError {
        check(error == .invalidJSON("outbounds must be an array"), "Non-array outbounds import throws typed error")
    } catch { check(false, "Non-array outbounds import unexpected error") }
    do {
        _ = try XrayParser.parseImportedJSON(Data("[1,2,3]".utf8))
        check(false, "Array of non-objects import throws")
    } catch let error as XrayParseError {
        check(error == .invalidJSON("array elements must be Xray config objects"), "Array of non-objects import throws typed error")
    } catch { check(false, "Array of non-objects import unexpected error") }
    do {
        _ = try XrayParser.parseImportedJSON(Data("{\"outbounds\":[".utf8))
        check(false, "Malformed JSON import throws")
    } catch let error as XrayParseError {
        check(error == .invalidJSON("malformed JSON"), "Malformed JSON import throws typed error")
    } catch { check(false, "Malformed JSON import unexpected error") }

    expectConfigError({
        _ = try XrayConfigBuilder.build(profile: XrayProfile(protocol: .vless, host: "example.com", port: 70000, userId: uuid))
    }, "Builder rejects invalid port")
    expectConfigError({
        var p = vlessReality
        p.transport.type = .ws
        _ = try XrayConfigBuilder.build(profile: p)
    }, "Builder rejects REALITY over WebSocket")
    expectConfigError({
        var p = vlessReality
        p.tls.publicKey = nil
        _ = try XrayConfigBuilder.build(profile: p)
    }, "Builder rejects REALITY without publicKey")
    expectConfigError({
        var p = hy2
        p.hysteria2 = XrayHysteria2Config(obfs: "salamander", obfsPassword: nil)
        _ = try XrayConfigBuilder.build(profile: p)
    }, "Builder rejects Hysteria2 obfs without password")
    expectConfigError({
        _ = try XrayConfigBuilder.build(profile: vlessReality,
                                        options: XrayBuildOptions(tun: XrayTUNSettings(name: "en0")))
    }, "Builder rejects non-utun macOS TUN name")
    expectConfigError({
        _ = try XrayConfigBuilder.build(profile: vlessReality,
                                        options: XrayBuildOptions(inboundMode: .proxy,
                                                                  proxy: XrayProxyInboundSettings(enableSOCKS: false, enableHTTP: false)))
    }, "Builder rejects proxy mode without any inbound")
    expectConfigError({
        _ = try XrayConfigBuilder.build(profile: vlessReality,
                                        options: XrayBuildOptions(inboundMode: .proxy,
                                                                  proxy: XrayProxyInboundSettings(socksPort: 10808, httpPort: 10808)))
    }, "Builder rejects equal SOCKS and HTTP ports")
    expectConfigError({
        _ = try XrayConfigBuilder.build(importedConfig: XrayImportedConfig(name: "bad", rawJSON: "{oops", isFullConfig: true))
    }, "Builder rejects malformed imported config")
    expectConfigError({
        _ = try XrayConfigBuilder.build(importedConfig: XrayImportedConfig(name: "bad", rawJSON: "{\"log\":{}}", isFullConfig: true))
    }, "Builder rejects imported full config without outbounds/inbounds")

    // MARK: Codable and redaction

    let profileWithAll = XrayProfile(id: "p-1",
                                     name: "Hy2",
                                     protocol: .hysteria2,
                                     host: "example.com",
                                     port: 443,
                                     password: "secret",
                                     encryption: nil,
                                     flow: nil,
                                     transport: XrayTransportConfig(type: .tcp, host: "h", path: "/", headerType: nil, serviceName: nil, mode: nil, authority: nil),
                                     security: .tls,
                                     tls: XrayTLSConfig(serverName: "example.com", alpn: ["h3"], fingerprint: "chrome", allowInsecure: true),
                                     hysteria2: XrayHysteria2Config(obfs: "salamander", obfsPassword: "obfspw", portHopping: "443"),
                                     sourceURI: hy2.sourceURI,
                                     sourceJSON: nil,
                                     subscriptionID: "sub",
                                     tags: ["tag"])
    let encodedProfile = try! JSONEncoder().encode(profileWithAll)
    let decodedProfile = try! JSONDecoder().decode(XrayProfile.self, from: encodedProfile)
    check(decodedProfile == profileWithAll && String(data: encodedProfile, encoding: .utf8)!.contains("\"protocol\":\"hysteria2\""),
          "XrayProfile Codable round-trips including protocol key")

    let subForRoundTrip = XraySubscription(id: "s-1", name: "Sub", url: "https://example.com/sub?token=secret",
                                           updateInterval: 7200, profiles: [profileWithAll],
                                           importedConfigs: [imported], userInfo: XraySubscriptionUserInfo(upload: 1, download: 2, total: 3, expire: 4),
                                           updatedAt: Date(timeIntervalSince1970: 1_700_000_000), skippedEntries: 2)
    let encodedSub = try! JSONEncoder().encode(subForRoundTrip)
    let decodedSub = try! JSONDecoder().decode(XraySubscription.self, from: encodedSub)
    check(decodedSub == subForRoundTrip,
          "XraySubscription Codable round-trips profiles, imported configs and userinfo")
    check(!String(describing: profileWithAll).contains("secret") &&
          !String(describing: subForRoundTrip).contains("secret"),
          "Model descriptions never leak credentials or tokens")
    check(!String(describing: XrayConfigError.invalidProfile("REALITY publicKey is required")).contains(pbk),
          "Config errors never include secrets")
}

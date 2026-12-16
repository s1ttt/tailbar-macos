import Foundation

func runXrayNetworkSelfTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }

    // MARK: State file schema / Codable round-trip

    let tunParams = XrayTunParameters(
        name: "utun8",
        gateways: ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
        autoSystemRoutingTable: ["0.0.0.0/0", "::/0"],
        autoOutboundsInterface: "auto",
        tailnetCIDRs: ["100.64.0.0/10", "fd7a:115c:a1e0::/48"],
        tunInboundPresent: true,
        serverHosts: ["203.0.113.5", "proxy.example.invalid"],
        serverIPs: ["203.0.113.5"]
    )
    let state = XrayNetworkState(
        enabled: true,
        state: .running,
        configId: "profile-1",
        pid: 4242,
        updatedAt: 1_700_000_000,
        helperPid: 100,
        failClosed: true,
        tun: tunParams
    )
    let encodedState = try! JSONEncoder().encode(state)
    let decodedState = try! JSONDecoder().decode(XrayNetworkState.self, from: encodedState)
    check(decodedState == state, "XrayNetworkState round-trips through Codable")
    check(decodedState.tun.ipv4Gateways == ["172.19.0.1/30"] &&
          decodedState.tun.ipv6Gateways == ["fdfe:dcba:9876::1/126"],
          "state tun parameters split IPv4 and IPv6 gateways")
    check(decodedState.enabled && decodedState.failClosed && decodedState.state == .running &&
          decodedState.configId == "profile-1" && decodedState.pid == 4242,
          "state file preserves enabled/state/configId/pid/failClosed")
    let stateJSON = String(data: encodedState, encoding: .utf8)!
    check(stateJSON.contains("\"state\":\"running\"") && stateJSON.contains("\"gateways\":["),
          "state JSON uses stable wire names for watchdog parsing")

    let marker = XrayRoutesMarker(
        xrayInterface: "utun8",
        tailscaleInterface: "utun5",
        exitNodeId: "exit1",
        updatedAt: 1_700_000_010
    )
    let decodedMarker = try! JSONDecoder().decode(
        XrayRoutesMarker.self,
        from: try! JSONEncoder().encode(marker)
    )
    check(decodedMarker == marker, "routes-ready marker round-trips through Codable")

    // Optional network fields on XrayStatus stay backwards compatible.
    let status = XrayStatus(
        state: .running,
        pid: 42,
        uptimeSeconds: 5,
        configId: "c",
        failClosed: true,
        tunInterface: "utun8",
        routesReady: true
    )
    let decodedStatus = try! JSONDecoder().decode(
        XrayStatus.self,
        from: try! JSONEncoder().encode(status)
    )
    check(decodedStatus == status && decodedStatus.failClosed == true &&
          decodedStatus.tunInterface == "utun8" && decodedStatus.routesReady == true,
          "XrayStatus optional failClosed/tunInterface/routesReady round-trip")
    let legacyStatusJSON = #"{"state":"disabled"}"#
    let legacyStatus = try! JSONDecoder().decode(XrayStatus.self, from: Data(legacyStatusJSON.utf8))
    check(legacyStatus.state == .disabled && legacyStatus.failClosed == nil &&
          legacyStatus.tunInterface == nil && legacyStatus.routesReady == nil,
          "legacy XrayStatus JSON without PR7 fields still decodes")

    // MARK: Config parsing

    let configJSON = #"""
    {
      "inbounds": [{
        "tag": "tun-in",
        "protocol": "tun",
        "settings": {
          "name": "utun9",
          "mtu": 1500,
          "gateway": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
          "autoSystemRoutingTable": ["0.0.0.0/0", "::/0"],
          "autoOutboundsInterface": "auto"
        }
      }],
      "outbounds": [{
        "tag": "proxy",
        "protocol": "vless",
        "settings": {
          "vnext": [{
            "address": "203.0.113.7",
            "port": 443,
            "users": [{"id": "test-id", "encryption": "none"}]
          }]
        }
      }],
      "routing": {
        "domainStrategy": "AsIs",
        "rules": [{
          "type": "field",
          "ruleTag": "tailnet-direct",
          "ip": ["100.64.0.0/10", "fd7a:115c:a1e0::/48"],
          "outboundTag": "direct"
        }]
      }
    }
    """#
    let configValue = try! JSONDecoder().decode(JSONValue.self, from: Data(configJSON.utf8))
    let parsed = XrayNetworkConfigParser.tunParameters(from: configValue)
    check(parsed.tunInboundPresent && parsed.name == "utun9" && parsed.autoOutboundsInterface == "auto",
          "config parser reads TUN inbound name/mode")
    check(parsed.ipv4Gateways == ["172.19.0.1/30"] &&
          parsed.ipv6Gateways == ["fdfe:dcba:9876::1/126"],
          "config parser extracts IPv4+IPv6 TUN gateways")
    check(parsed.serverHosts == ["203.0.113.7"] && parsed.serverIPs == ["203.0.113.7"],
          "config parser extracts outbound server address for fail-closed allow rule")
    check(parsed.tailnetCIDRs == ["100.64.0.0/10", "fd7a:115c:a1e0::/48"],
          "config parser reads tailnet-exclusion CIDRs from routing rule")

    // MARK: TUN detection

    let xrayIfconfig = """
    lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST>
    \tinet 127.0.0.1 netmask 0xff000000
    en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \tinet 192.168.1.50 netmask 0xffffff00
    utun5: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
    \tinet 100.66.26.29 --> 100.66.26.29 netmask 0xffffffff
    utun8: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1500
    \tinet 172.19.0.2 --> 172.19.0.1 netmask 0xfffffffc
    \tinet6 fe80::ac13:2ff:fe0:1%utun8 prefixlen 64 scopeid 0x14
    """
    check(XrayTunDetector.detect(ifconfig: xrayIfconfig, parameters: XrayTunParameters()) == "utun8",
          "Xray TUN detected by 172.19.0.1/30 gateway/local address")
    let incyIfconfig = """
    en0: flags=8863<UP> mtu 1500
    \tinet 192.168.1.50 netmask 0xffffff00
    utun4: flags=8051<UP> mtu 1500
    \tinet 198.18.0.2 --> 198.18.0.1 netmask 0xffff0000
    utun5: flags=8051<UP> mtu 1280
    \tinet 100.64.0.1 --> 100.64.0.1 netmask 0xffffffff
    """
    check(XrayTunDetector.detect(ifconfig: incyIfconfig, parameters: XrayTunParameters()) == nil,
          "INCY 198.18.0.2 utun is not mistaken for Xray TUN")
    let happIfconfig = """
    en0: flags=8863<UP> mtu 1500
    \tinet 172.20.10.4 netmask 0xfffffff0
    utun225: flags=8051<UP> mtu 1500
    \tinet 169.254.10.2 --> 169.254.10.1 netmask 0xfffffffc
    """
    check(XrayTunDetector.detect(ifconfig: happIfconfig, parameters: XrayTunParameters()) == nil,
          "Happ 169.254.10.x utun is not mistaken for Xray TUN")
    let customParams = XrayTunParameters(gateways: ["10.77.0.1/30"])
    let customIfconfig = """
    utun11: flags=8051<UP> mtu 1500
    \tinet 10.77.0.2 --> 10.77.0.1 netmask 0xfffffffc
    """
    check(XrayTunDetector.detect(ifconfig: customIfconfig, parameters: customParams) == "utun11",
          "Xray TUN detection uses gateways from the active profile")
    let ipv6OnlyParams = XrayTunParameters(gateways: ["fd00:1234::1/126"])
    let ipv6Ifconfig = """
    utun12: flags=8051<UP> mtu 1500
    \tinet6 fd00:1234::2 prefixlen 126
    """
    check(XrayTunDetector.detect(ifconfig: ipv6Ifconfig, parameters: ipv6OnlyParams) == "utun12",
          "Xray TUN detects IPv6 gateway addresses too")
    check(XrayTunDetector.detect(ifconfig: ipv6Ifconfig, parameters: XrayTunParameters()) == nil,
          "IPv6-only custom gateway does not match default 172.19 parameters")

    // MARK: Fail-closed state transitions

    func activeState(_ stateValue: XrayState, enabled: Bool = true) -> XrayNetworkState {
        XrayNetworkState(
            enabled: enabled,
            state: stateValue,
            configId: "c1",
            pid: 10,
            updatedAt: 1_700_000_000,
            helperPid: 5,
            failClosed: enabled,
            tun: tunParams
        )
    }
    let disabledDecision = XrayNetworkPolicy.evaluate(state: nil, tunInterface: nil, now: 1_700_000_000)
    check(disabledDecision.phase == .disabled && !disabledDecision.firewallRequired &&
          !disabledDecision.failClosedBlockingDirect,
          "no state file means legacy mode with fail-closed firewall off")
    let explicitStop = activeState(.disabled, enabled: false)
    let stopDecision = XrayNetworkPolicy.evaluate(state: explicitStop, tunInterface: "utun8", now: 1_700_000_000)
    check(stopDecision.phase == .disabled && !stopDecision.firewallRequired,
          "explicit stop/disabled unblocks and releases firewall")

    let startingDecision = XrayNetworkPolicy.evaluate(state: activeState(.starting), tunInterface: nil, now: 1_700_000_000)
    check(startingDecision.phase == .failClosed(reason: "starting", tunInterface: nil) &&
          startingDecision.firewallRequired && startingDecision.failClosedBlockingDirect && !startingDecision.routesReady,
          "starting state blocks direct traffic fail-closed")

    let failedWithStaleTun = XrayNetworkPolicy.evaluate(state: activeState(.failed), tunInterface: "utun8", now: 1_700_000_000)
    check(failedWithStaleTun.phase == .failClosed(reason: "failed_or_restarting", tunInterface: "utun8") &&
          failedWithStaleTun.failClosedBlockingDirect,
          "failed/restarting state stays fail-closed even if a stale TUN lingers")

    let runningNoTun = XrayNetworkPolicy.evaluate(state: activeState(.running), tunInterface: nil, now: 1_700_000_000)
    check(runningNoTun.phase == .failClosed(reason: "tun_missing", tunInterface: nil) &&
          runningNoTun.firewallRequired && !runningNoTun.routesReady,
          "running process without TUN stays fail-closed")

    let staleMarker = XrayRoutesMarker(xrayInterface: "utun8", updatedAt: 1_699_999_000)
    let runningTunStaleMarker = XrayNetworkPolicy.evaluate(
        state: activeState(.running),
        tunInterface: "utun8",
        marker: staleMarker,
        now: 1_700_000_000
    )
    check(runningTunStaleMarker.phase == .tunnelUp(tunInterface: "utun8", routesReady: false) &&
          runningTunStaleMarker.firewallRequired && runningTunStaleMarker.failClosedBlockingDirect &&
          !runningTunStaleMarker.routesReady,
          "TUN without fresh routes-ready marker keeps direct-egress firewall active")

    let wrongIfaceMarker = XrayRoutesMarker(xrayInterface: "utun9", updatedAt: 1_700_000_000)
    let wrongMarkerDecision = XrayNetworkPolicy.evaluate(
        state: activeState(.running),
        tunInterface: "utun8",
        marker: wrongIfaceMarker,
        now: 1_700_000_000
    )
    check(!wrongMarkerDecision.routesReady, "routes-ready marker for a different TUN does not count as ready")

    let freshMarker = XrayRoutesMarker(xrayInterface: "utun8", updatedAt: 1_700_000_000)
    let healthyDecision = XrayNetworkPolicy.evaluate(
        state: activeState(.running),
        tunInterface: "utun8",
        marker: freshMarker,
        now: 1_700_000_000
    )
    check(healthyDecision.phase == .tunnelUp(tunInterface: "utun8", routesReady: true) &&
          healthyDecision.firewallRequired && healthyDecision.failClosedBlockingDirect && healthyDecision.routesReady,
          "running Xray with TUN and fresh marker routes traffic via TUN while keeping direct-egress block")
    let disabledDecision2 = XrayNetworkPolicy.evaluate(state: activeState(.disabled, enabled: false),
                                                       tunInterface: nil, now: 1_700_000_000)
    check(!disabledDecision2.firewallRequired && disabledDecision2.phase == .disabled,
          "enabled=false state disables firewall")

    // MARK: Fail-closed pf anchor rules

    let rules = XrayFirewallRules.rules(
        serverIPs: ["203.0.113.7", "203.0.113.7", "not-an-ip; pass all", "2001:db8::1"],
        dnsServers: ["192.0.2.53", "bad dns value"]
    )
    check(rules.contains("pass out quick on lo0 all") &&
          rules.contains("pass in quick on lo0 all") &&
          rules.contains("pass out quick inet from any to 127.0.0.0/8") &&
          rules.contains("pass in quick inet from 127.0.0.0/8 to any"),
          "pf rules keep loopback open in both directions")
    check(rules.contains("pass out quick on utun* all"), "pf rules allow TUN traffic (Xray/Tailscale utuns)")
    let rulesWithUtuns = XrayFirewallRules.rules(serverIPs: [], dnsServers: [], utunInterfaces: ["utun8", "utun5", "en0", "bad;iface"])
    check(rulesWithUtuns.contains("pass out quick on { utun5, utun8 } all") &&
          !rulesWithUtuns.contains("en0") && !rulesWithUtuns.contains("bad;iface"),
          "pf rules include explicit valid utun interfaces and reject non-utun/injection names")
    check(rules.contains("proto udp from any port 68 to any port 67"), "pf rules keep DHCPv4 open")
    check(rules.contains("192.168.0.0/16") && rules.contains("172.16.0.0/12") && rules.contains("10.0.0.0/8") &&
          rules.contains("169.254.0.0/16"),
          "pf rules keep private/LAN destinations open")
    check(rules.contains("pass out quick inet from any to 203.0.113.7 keep state"),
          "pf rules allow Xray server endpoint IPv4")
    check(rules.contains("pass out quick inet6 from any to 2001:db8::1 keep state"),
          "pf rules allow Xray server endpoint IPv6")
    check(!rules.contains("not-an-ip") && !rules.contains("bad dns"), "pf rules reject non-IP injection strings")
    check(rules.contains("proto udp from any to 192.0.2.53 port 53") &&
          rules.contains("proto tcp from any to 192.0.2.53 port 53"),
          "pf rules allow system DNS resolvers for resolver/Xray startup")
    check(rules.hasSuffix("block drop out quick all\n"), "pf rules end with catch-all direct-egress drop")
    let ruleLines = rules.split(separator: "\n").filter { !$0.hasPrefix("#") }
    check(ruleLines.last == "block drop out quick all", "catch-all drop is the final pf rule")

    // MARK: Route / cleanup plans

    let running = activeState(.running)
    let exitPlan = XrayRoutePlanner.plan(
        state: running,
        tunInterface: "utun8",
        tailscaleInterface: "utun5",
        tailscaleRunning: true,
        exitNodeId: "exit1",
        marker: freshMarker,
        now: 1_700_000_000
    )
    check(exitPlan.configureXrayRoutes && exitPlan.failClosedFirewall && exitPlan.defaultViaXray,
          "Xray healthy plan configures routes and keeps fail-closed firewall")
    check(exitPlan.useExitNode && exitPlan.redirectProtectedIPv4ToTailscale,
          "exit-node plan redirects all Xray protected IPv4 prefixes + halves to Tailscale utun")
    check(exitPlan.pinTailnetRoutes && exitPlan.tailnetIPv4CIDRs == ["100.64.0.0/10"] &&
          exitPlan.tailnetIPv6CIDRs == ["fd7a:115c:a1e0::/48"],
          "tailnet CIDRs stay pinned to Tailscale utun")
    check(exitPlan.scopedDefaultViaXray && exitPlan.syncTailscaleHostRoutesViaXray,
          "exit-node plan installs scoped default/host routes for tailscaled underlay via Xray TUN")
    check(!exitPlan.exitDNSSystemOverride && exitPlan.writesRoutesMarker,
          "Xray mode does not install system DNS override and writes routes marker")
    check(exitPlan.tailscaledRestartOnModeChange, "healthy Xray plan signals tailscaled route-mode transition")

    let noExitPlan = XrayRoutePlanner.plan(
        state: running,
        tunInterface: "utun8",
        tailscaleInterface: "utun5",
        tailscaleRunning: true,
        exitNodeId: nil,
        marker: freshMarker,
        now: 1_700_000_000
    )
    check(!noExitPlan.useExitNode && !noExitPlan.redirectProtectedIPv4ToTailscale && noExitPlan.defaultViaXray,
          "without exit node internet follows Xray TUN default while tailnet stays on Tailscale utun")
    check(noExitPlan.pinTailnetRoutes && noExitPlan.scopedDefaultViaXray,
          "without exit node tailnet routes and tailscaled scoped underlay still use Xray TUN")

    let startingPlan = XrayRoutePlanner.plan(
        state: activeState(.starting),
        tunInterface: nil,
        tailscaleInterface: "utun5",
        tailscaleRunning: true,
        exitNodeId: "exit1",
        now: 1_700_000_000
    )
    check(startingPlan.phase == .failClosed(reason: "starting", tunInterface: nil) &&
          startingPlan.cleanupXrayRoutes && startingPlan.cleanupLegacyRoutes &&
          !startingPlan.configureXrayRoutes && startingPlan.failClosedFirewall && !startingPlan.writesRoutesMarker,
          "starting plan cleans route state and keeps fail-closed firewall, no marker")
    let disabledPlan = XrayRoutePlanner.plan(
        state: explicitStop,
        tunInterface: nil,
        tailscaleInterface: "utun5",
        tailscaleRunning: true,
        exitNodeId: "exit1"
    )
    check(disabledPlan.phase == .disabled && disabledPlan.cleanupXrayRoutes &&
          !disabledPlan.failClosedFirewall && !disabledPlan.configureXrayRoutes && !disabledPlan.cleanupLegacyRoutes,
          "disabled plan hands routing back to legacy branch and drops Xray cleanup")

    let stopCleanup = XrayCleanupPlanner.plan(for: .stop)
    check(stopCleanup.removeFailClosedFirewall && stopCleanup.removeRoutesMarker &&
          stopCleanup.removeTunnelDefault && stopCleanup.removeScopedXrayDefault &&
          stopCleanup.removeXrayHostRoutes && stopCleanup.removeRedirectedPrefixes &&
          stopCleanup.restorePhysicalDefault && stopCleanup.restoreConflictingClientRoutes &&
          stopCleanup.cleanupLegacyRoutes,
          "stop/shutdown cleanup plan removes firewall, marker and all Xray-owned routes")
    let wakeCleanup = XrayCleanupPlanner.plan(for: .sleepWake)
    check(!wakeCleanup.removeFailClosedFirewall && wakeCleanup.removeRoutesMarker &&
          wakeCleanup.removeTunnelDefault && wakeCleanup.restorePhysicalDefault &&
          !wakeCleanup.restoreConflictingClientRoutes,
          "sleep/wake cleanup plan keeps fail-closed firewall and rebuilds routes")
    let failClosedCleanup = XrayCleanupPlanner.plan(for: .failClosed)
    check(!failClosedCleanup.removeFailClosedFirewall && failClosedCleanup.removeRoutesMarker &&
          failClosedCleanup.restorePhysicalDefault && !failClosedCleanup.restoreConflictingClientRoutes,
          "fail-closed cleanup plan keeps direct-egress block while clearing stale routes")
    let staleCleanup = XrayCleanupPlanner.plan(for: .staleStartup)
    check(staleCleanup.removeFailClosedFirewall && staleCleanup.removeRoutesMarker &&
          staleCleanup.restorePhysicalDefault && staleCleanup.restoreConflictingClientRoutes,
          "stale helper-start cleanup plan removes firewall/state leftovers")

    check(XrayTunParameters.protectedIPv4Prefixes ==
          ["1.0.0.0/8", "2.0.0.0/7", "4.0.0.0/6", "8.0.0.0/5", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2", "128.0.0.0/1"],
          "Xray protected IPv4 prefixes match Xray-core darwin set")
    check(XrayTunParameters.protectedIPv6Prefixes ==
          ["100::/8", "200::/7", "400::/6", "800::/5", "1000::/4", "2000::/3", "4000::/2", "8000::/1"],
          "Xray protected IPv6 prefixes match Xray-core darwin set")
    check(XrayIPAddress.nextIPv4("172.19.0.1") == "172.19.0.2" &&
          XrayIPAddress.nextIPv4("192.168.1.255") == "192.168.2.0",
          "IPv4 next-address helper carries across octets")

    let sleepIfconfig = """
    en0: flags=8863<UP>
    \tinet 172.20.10.4 netmask 0xfffffff0
    utun5: flags=8051<UP>
    \tinet 100.64.0.1 --> 100.64.0.1
    utun8: flags=8051<UP> mtu 1500
    \tinet 172.19.0.2 --> 172.19.0.1 netmask 0xfffffffc
    """
    check(xrayTunnelPresent(ifconfig: sleepIfconfig), "SleepWake detects Xray TUN for wake wait")
    check(clientTunnelPresent(ifconfig: sleepIfconfig), "Xray TUN counts as active client tunnel for wake/repair")
    check(!xrayTunnelPresent(ifconfig: incyIfconfig) && !xrayTunnelPresent(ifconfig: happIfconfig),
          "Xray TUN detection is distinct from INCY/Happ")
}

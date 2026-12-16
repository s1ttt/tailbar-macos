import Foundation

func runAppUpdateSelfTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }

    // Version normalization/comparison.
    check(normalizedAppVersion("v0.10.1") == "0.10.1", "app version strips leading v")
    check(normalizedAppVersion("0.10.1+build.9") == "0.10.1", "app version strips build suffix")
    check(normalizedAppVersion("") == nil && normalizedAppVersion("1..2") == nil && normalizedAppVersion("abc") == nil,
          "invalid app versions are rejected")
    check(isNewerAppVersion("0.10.2", than: "0.10.1"), "patch version comparison detects newer patch")
    check(isNewerAppVersion("0.11", than: "0.10.9"), "minor version comparison pads missing components")
    check(isNewerAppVersion("1.0", than: "0.99.99"), "major version comparison orders correctly")
    check(!isNewerAppVersion("0.10.1", than: "0.10.1"), "equal versions are not newer")
    check(!isNewerAppVersion("0.10.0", than: "0.10.1"), "older versions are not offered as updates")
    check(!isNewerAppVersion("not-a-version", than: "0.10.1"), "invalid candidate version is not offered")

    // GitHub release JSON parsing and expected asset names.
    let releaseJSON = #"{"tag_name":"v0.10.2","html_url":"https://github.com/s1ttt/tailbar-macos/releases/tag/v0.10.2","assets":[{"name":"Tailbar-v0.10.2-macos-arm64.zip"},{"name":"Tailbar-v0.10.2-macos-arm64.zip.sha256"}]}"#
    let release = try! parseTailbarLatestRelease(Data(releaseJSON.utf8))
    check(release.version == "0.10.2" && release.htmlURL?.hasSuffix("/v0.10.2") == true,
          "latest release JSON parses tag and release page URL")
    check(release.containsAsset(named: expectedReleaseZipName(for: "0.10.2")) &&
          release.containsAsset(named: expectedReleaseSHA256Name(for: "0.10.2")),
          "latest release JSON parses expected ZIP and checksum assets")
    check(!release.containsAsset(named: expectedReleaseZipName(for: "0.10.1")),
          "release asset lookup does not confuse versions")
    do {
        _ = try parseTailbarLatestRelease(Data(#"{"tag_name":"0.10.2","assets":[]}"#.utf8))
        check(false, "release tag without leading v must be rejected")
    } catch let error as TailbarUpdateSupportError {
        check(error == .invalidReleaseTag("0.10.2"), "release tag without leading v reports invalid tag")
    } catch {
        check(false, "release parse threw unexpected error type")
    }

    // SHA-256 file parsing (shasum format, optional binary marker, filename guard).
    let digest = String(repeating: "a", count: 64)
    let zipName = expectedReleaseZipName(for: "0.10.2")
    check((try? parseChecksumFile("\(digest)  \(zipName)\n", expectedFileName: zipName)) == digest,
          "checksum parser accepts shasum output for the expected ZIP")
    check((try? parseChecksumFile("\(digest) *\(zipName)\n", expectedFileName: zipName)) == digest,
          "checksum parser accepts binary-mode marker")
    do {
        _ = try parseChecksumFile("\(digest)  other.zip\n", expectedFileName: zipName)
        check(false, "checksum parser must reject a different filename")
    } catch let error as TailbarUpdateSupportError {
        check(error != .invalidReleaseTag(""), "checksum parser rejects wrong filename")
    } catch {
        check(false, "checksum filename rejection threw unexpected error type")
    }
    do {
        _ = try parseChecksumFile("xyz  \(zipName)\n", expectedFileName: zipName)
        check(false, "checksum parser must reject a malformed digest")
    } catch is TailbarUpdateSupportError {
        check(true, "checksum parser rejects malformed digest")
    } catch {
        check(false, "checksum digest rejection threw unexpected error type")
    }

    // App-update IPC actions and optional response status round-trip.
    let installRequest = XrayHelperRequest(action: .installUpdate, id: "update-1")
    let decodedInstall = try! XrayLineCodec.decodeLine(
        XrayHelperRequest.self,
        from: try! XrayLineCodec.encodeLine(installRequest)
    )
    check(decodedInstall == installRequest && decodedInstall.action == .installUpdate,
          "installUpdate request roundtrips over helper JSON-lines")
    let installRaw = try! JSONSerialization.jsonObject(
        with: XrayLineCodec.encodeLine(installRequest).dropLast()
    ) as? [String: Any]
    check(installRaw?["action"] as? String == "installUpdate" && installRaw?["version"] as? Int == 1,
          "installUpdate request uses stable wire action name")
    let statusRequest = XrayHelperRequest(action: .updateStatus, id: "update-2")
    check((try! XrayLineCodec.decodeLine(XrayHelperRequest.self, from: try! XrayLineCodec.encodeLine(statusRequest))).action == .updateStatus,
          "updateStatus request roundtrips over helper JSON-lines")

    let updateStatus = AppUpdateStatus(phase: .downloading, targetVersion: "0.10.2",
                                       message: "Downloading Tailbar v0.10.2…", error: nil, updatedAt: 1234)
    let updateResponse = XrayHelperResponse.updateSuccess(id: "update-1", updateStatus: updateStatus)
    let decodedUpdateResponse = try! XrayLineCodec.decodeLine(
        XrayHelperResponse.self,
        from: try! XrayLineCodec.encodeLine(updateResponse)
    )
    check(decodedUpdateResponse.ok && decodedUpdateResponse.updateStatus == updateStatus &&
          decodedUpdateResponse.status == nil,
          "update response roundtrips with AppUpdateStatus and no Xray status")
    let legacyResponseJSON = #"{"version":1,"id":"req-1","ok":true,"status":{"state":"disabled"}}"#
    let legacyResponse = try! JSONDecoder().decode(XrayHelperResponse.self, from: Data(legacyResponseJSON.utf8))
    check(legacyResponse.ok && legacyResponse.updateStatus == nil && legacyResponse.status?.state == .disabled,
          "older helper responses without updateStatus still decode")
    check(AppUpdatePhase.checking.isActive && AppUpdatePhase.installing.isActive &&
          !AppUpdatePhase.idle.isActive && !AppUpdatePhase.installed.isActive && !AppUpdatePhase.failed.isActive,
          "only in-flight update phases are active")

    // UI state strings and button availability.
    var state = AppUpdateState(installedVersion: "0.10.1")
    check(!state.updateAvailable && !state.canInstall && state.summaryLine.contains("Check GitHub"),
          "fresh app-update state shows installed version before checking")
    state.checking = true
    check(state.checkButtonTitle == "Checking…" && state.summaryLine.contains("Checking"),
          "checking state updates label")
    state.checking = false
    state.latestVersion = "0.10.2"
    check(state.updateAvailable && state.canInstall &&
          state.summaryLine == "v0.10.1 → v0.10.2 available" &&
          state.installButtonTitle == "Update to v0.10.2",
          "newer release exposes install action with version")
    state.latestVersion = "0.10.1"
    check(!state.updateAvailable && !state.canInstall && state.summaryLine == "v0.10.1 · Up to date",
          "equal latest release is shown as up to date")
    state.updating = true
    state.progress = "Installing Tailbar v0.10.2…"
    check(state.summaryLine == state.progress && state.installButtonTitle == "Updating…",
          "update progress is shown while installing")
    state.updating = false
    state.lastError = "network error"
    check(state.summaryLine == "⚠ network error", "update errors are surfaced in Settings")
    check(TailbarUpdateConstants.appBundlePath == "/Applications/Tailbar.app" &&
          TailbarUpdateConstants.latestReleaseAPI.absoluteString == "https://api.github.com/repos/s1ttt/tailbar-macos/releases/latest",
          "updater targets the official Tailbar GitHub releases")
}

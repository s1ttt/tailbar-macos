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

    // Helper bundle installation planning: all regular files, subdirectories,
    // executable/data modes, explicit plist destination, required core checks
    // and rejection of symlinks/unsafe paths.
    func baseHelperEntries() -> [HelperBundleEntry] {
        [
            HelperBundleEntry(area: .helperTools, relativePath: "TailbarHelper", kind: .regularFile, isExecutable: true),
            HelperBundleEntry(area: .helperTools, relativePath: "xray", kind: .regularFile, isExecutable: true),
            HelperBundleEntry(area: .helperTools, relativePath: "geoip.dat", kind: .regularFile, isExecutable: false),
            HelperBundleEntry(area: .helperTools, relativePath: "geosite.dat", kind: .regularFile, isExecutable: false),
            HelperBundleEntry(area: .helperResources, relativePath: "tailscaled-wrapper.sh", kind: .regularFile, isExecutable: true),
            HelperBundleEntry(area: .helperResources, relativePath: "tailscale-watchdog.sh", kind: .regularFile, isExecutable: true),
            HelperBundleEntry(area: .helperResources, relativePath: "app.tailbar.helperd.plist", kind: .regularFile, isExecutable: false),
        ]
    }
    do {
        let plan = try planHelperInstall(entries: baseHelperEntries(),
                                         helperDirectoryPath: "/Library/PrivilegedHelperTools/app.tailbar.helper",
                                         helperPlistPath: "/Library/LaunchDaemons/app.tailbar.helperd.plist")
        check(plan.count == 7, "helper planner maps all seven core files")
        check(plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/TailbarHelper" && $0.isExecutable } &&
              plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/Resources/tailscaled-wrapper.sh" && $0.isExecutable } &&
              plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/geoip.dat" && !$0.isExecutable } &&
              plan.contains { $0.destinationPath == "/Library/LaunchDaemons/app.tailbar.helperd.plist" && !$0.isExecutable } &&
              !plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/Resources/app.tailbar.helperd.plist" },
              "helper planner puts plist template only in LaunchDaemons and preserves modes")
    } catch {
        check(false, "helper planner rejected valid core bundle: \(error.localizedDescription)")
    }
    do {
        var entries = baseHelperEntries()
        entries.append(HelperBundleEntry(area: .helperTools, relativePath: "future-tool", kind: .regularFile, isExecutable: true))
        entries.append(HelperBundleEntry(area: .helperTools, relativePath: "data/extra.dat", kind: .regularFile, isExecutable: false))
        entries.append(HelperBundleEntry(area: .helperTools, relativePath: "data", kind: .directory, isExecutable: false))
        entries.append(HelperBundleEntry(area: .helperResources, relativePath: "future-worker.sh", kind: .regularFile, isExecutable: true))
        entries.append(HelperBundleEntry(area: .helperResources, relativePath: "nested", kind: .directory, isExecutable: false))
        entries.append(HelperBundleEntry(area: .helperResources, relativePath: "nested/helper.json", kind: .regularFile, isExecutable: false))
        let plan = try planHelperInstall(entries: entries,
                                         helperDirectoryPath: "/Library/PrivilegedHelperTools/app.tailbar.helper",
                                         helperPlistPath: "/Library/LaunchDaemons/app.tailbar.helperd.plist")
        check(plan.count == 11 &&
              plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/future-tool" && $0.isExecutable } &&
              plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/data/extra.dat" && !$0.isExecutable } &&
              plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/Resources/future-worker.sh" && $0.isExecutable } &&
              plan.contains { $0.destinationPath == "/Library/PrivilegedHelperTools/app.tailbar.helper/Resources/nested/helper.json" && !$0.isExecutable },
              "helper planner installs future helper files and subdirectories preserving modes")
    } catch {
        check(false, "helper planner rejected valid future helper files: \(error.localizedDescription)")
    }
    let symlinkEntries = baseHelperEntries() + [HelperBundleEntry(area: .helperTools, relativePath: "link", kind: .symlink, isExecutable: false)]
    do {
        _ = try planHelperInstall(entries: symlinkEntries, helperDirectoryPath: "/h", helperPlistPath: "/p")
        check(false, "helper planner must reject symlinks")
    } catch let error as HelperInstallPlanError {
        check(error == .symlinkNotAllowed("Contents/Library/HelperTools/link"), "helper planner rejects symlink entries")
    } catch { check(false, "helper planner symlink rejection threw unexpected error") }
    for badPath in ["/etc/passwd", "../escape", "a/../../b", "a//b", "./x", "a/\u{1}b"] {
        let badEntries = baseHelperEntries() + [HelperBundleEntry(area: .helperTools, relativePath: badPath, kind: .regularFile, isExecutable: false)]
        do {
            _ = try planHelperInstall(entries: badEntries, helperDirectoryPath: "/h", helperPlistPath: "/p")
            check(false, "helper planner must reject unsafe path \(badPath)")
        } catch is HelperInstallPlanError {
            check(true, "helper planner rejects unsafe path \(badPath)")
        } catch { check(false, "helper planner unsafe path threw unexpected error") }
    }
    let missingCore = baseHelperEntries().filter { $0.relativePath != "geoip.dat" }
    do {
        _ = try planHelperInstall(entries: missingCore, helperDirectoryPath: "/h", helperPlistPath: "/p")
        check(false, "helper planner must reject missing required core file")
    } catch let error as HelperInstallPlanError {
        check(error == .requiredFileMissing("Contents/Library/HelperTools/geoip.dat"),
              "helper planner rejects bundle missing required core file")
    } catch { check(false, "helper planner missing core threw unexpected error") }
    var nonExec = baseHelperEntries()
    nonExec[0] = HelperBundleEntry(area: .helperTools, relativePath: "TailbarHelper", kind: .regularFile, isExecutable: false)
    do {
        _ = try planHelperInstall(entries: nonExec, helperDirectoryPath: "/h", helperPlistPath: "/p")
        check(false, "helper planner must reject non-executable required helper")
    } catch let error as HelperInstallPlanError {
        check(error == .requiredFileNotExecutable("Contents/Library/HelperTools/TailbarHelper"),
              "helper planner rejects non-executable required helper")
    } catch { check(false, "helper planner executable check threw unexpected error") }

    // Durable journal/recovery classification.
    check(classifyUpdateRecovery(phase: .installing, targetVersion: "0.10.2", currentAppVersion: "0.10.1",
                                  requiredFilesPresent: false, hasJournal: true) == .recoverFromJournal,
          "active install phase with journal triggers recovery rollback")
    check(classifyUpdateRecovery(phase: .downloading, targetVersion: "0.10.2", currentAppVersion: "0.10.1",
                                  requiredFilesPresent: false, hasJournal: false) == .interrupted("Update was interrupted before completion"),
          "active phase without journal is marked interrupted/failed")
    check(classifyUpdateRecovery(phase: .restartingHelper, targetVersion: "0.10.2", currentAppVersion: "0.10.2",
                                  requiredFilesPresent: true, hasJournal: true) == .finalizeInstalled,
          "restarting-helper finalizes to installed when app version matches and files are present")
    if case .rollbackRestarting(let reason) = classifyUpdateRecovery(phase: .restartingHelper, targetVersion: "0.10.2",
                                                                     currentAppVersion: "0.10.1",
                                                                     requiredFilesPresent: true, hasJournal: true) {
        check(reason.contains("0.10.1") && reason.contains("0.10.2"),
              "restarting-helper rolls back when installed app version does not match target")
    } else {
        check(false, "restarting-helper version mismatch must request rollback")
    }
    if case .rollbackRestarting = classifyUpdateRecovery(phase: .restartingHelper, targetVersion: "0.10.2",
                                                         currentAppVersion: "0.10.2",
                                                         requiredFilesPresent: false, hasJournal: true) {
        check(true, "restarting-helper rolls back when helper files are incomplete")
    } else {
        check(false, "restarting-helper missing helper files must request rollback")
    }
    check(classifyUpdateRecovery(phase: .installed, targetVersion: "0.10.2", currentAppVersion: "0.10.2",
                                  requiredFilesPresent: true, hasJournal: false) == .none,
          "installed/failed/idle statuses are left alone on startup")

    let journal = UpdateTransactionJournal(
        schemaVersion: 1, targetVersion: "0.10.2",
        workDir: "/tmp/work-abc",
        backupAppPath: "/tmp/Tailbar.app.backup-update-20261216-120000-ab12cd34",
        appExistedBefore: true,
        helperBackups: [UpdateTransactionRecord(destinationPath: "/tmp/helper/TailbarHelper",
                                               backupPath: "/tmp/work-abc/helper-backup/0-TailbarHelper",
                                               existedBefore: true)],
        plistPath: "/tmp/helperd.plist", plistChanged: false, phase: .installing, startedAt: 1
    )
    let journalData = try! JSONEncoder().encode(journal)
    check((try? JSONDecoder().decode(UpdateTransactionJournal.self, from: journalData)) == journal,
          "update transaction journal Codable round-trips")
    check(updateJournalPath(forStatusPath: "/Library/Application Support/Tailbar/update/status.json")
            == "/Library/Application Support/Tailbar/update/journal.json",
          "journal path lives next to status.json")

    // In-app backup retention and stale work directory cleanup names.
    let backupNames = [
        "Tailbar.app",
        "Tailbar.app.backup-20261216-120000",
        "Tailbar.app.backup-update-20261216-120000-aaaaaaaa",
        "Tailbar.app.backup-update-20261216-130000-bbbbbbbb",
        "Tailbar.app.backup-update-20261216-140000-cccccccc",
        "Other.app.backup-update-20261216-150000-dddddddd",
        "custom-backup",
    ]
    check(inAppBackupPruneCandidates(existingNames: backupNames, appName: "Tailbar.app") ==
            ["Tailbar.app.backup-update-20261216-120000-aaaaaaaa"],
          "backup pruning removes only old in-app backup-update-* bundles, keeping the newest two")
    check(inAppBackupPruneCandidates(existingNames: ["Tailbar.app.backup-20261216-120000"], appName: "Tailbar.app").isEmpty,
          "backup pruning never touches installer/user backups with other names")
    check(makeInAppBackupAppPath(appBundlePath: "/Applications/Tailbar.app",
                                 timestamp: "20261216-120000", token: "ab12cd34")
            == "/Applications/Tailbar.app.backup-update-20261216-120000-ab12cd34",
          "new in-app backup name has timestamp and random token")
    check(staleWorkDirectoryNames(existingNames: ["work-a", "work-b", "other", "work-"], excluding: "work-b")
            == ["work-", "work-a"],
          "stale work directory cleanup matches only work-* entries and excludes current")
    check(TailbarUpdateConstants.maxArchiveBytes == 200 * 1024 * 1024 &&
          TailbarUpdateConstants.maxMetadataBytes == 1024 * 1024 &&
          TailbarUpdateConstants.maxArchiveBytes > 17 * 1024 * 1024 &&
          TailbarUpdateConstants.updatePollDeadlineSeconds > 700,
          "download limits accept the ~17 MB release and polling deadline exceeds worst-case helper time")

    // Code signature identity parsing/validation (ad-hoc accepted; Developer ID consistency checked).
    let adHocApp = parseCodesignDetails("Identifier=app.tailbar.menubar\nTeamIdentifier=not set\nSignature=adhoc\n")
    let adHocHelper = parseCodesignDetails("Identifier=app.tailbar.helper\nTeamIdentifier=not set\nSignature=adhoc\n")
    let adHocXray = parseCodesignDetails("Identifier=app.tailbar.xray\nTeamIdentifier=not set\nSignature=adhoc\n")
    check(adHocApp.identifier == "app.tailbar.menubar" && adHocApp.isAdHoc && adHocApp.teamIdentifier == nil,
          "codesign details parser reads ad-hoc identifier/team")
    do {
        try validateCodeSignatureIdentities(app: adHocApp, helper: adHocHelper, xray: adHocXray)
        check(true, "ad-hoc app/helper/xray signatures with matching identifiers pass")
    } catch { check(false, "ad-hoc signatures should pass: \(error.localizedDescription)") }
    var wrongHelper = adHocHelper
    wrongHelper.identifier = "app.tailbar.wrong"
    do {
        try validateCodeSignatureIdentities(app: adHocApp, helper: wrongHelper, xray: adHocXray)
        check(false, "wrong helper identifier must be rejected")
    } catch let error as CodeSignatureIdentityError {
        check(error == .wrongIdentifier(component: "TailbarHelper", expected: "app.tailbar.helper", actual: "app.tailbar.wrong"),
              "codesign validation rejects wrong helper identifier")
    } catch { check(false, "wrong identifier threw unexpected error") }
    let devApp = parseCodesignDetails("Identifier=app.tailbar.menubar\nTeamIdentifier=TEAM123456\nAuthority=Developer ID Application: Example (TEAM123456)\n")
    let devHelper = parseCodesignDetails("Identifier=app.tailbar.helper\nTeamIdentifier=TEAM123456\nAuthority=Developer ID Application: Example (TEAM123456)\n")
    let devXray = parseCodesignDetails("Identifier=app.tailbar.xray\nTeamIdentifier=TEAM123456\nAuthority=Developer ID Application: Example (TEAM123456)\n")
    do {
        try validateCodeSignatureIdentities(app: devApp, helper: devHelper, xray: devXray)
        check(true, "Developer ID signatures with consistent TeamIdentifier/Authority pass")
    } catch { check(false, "consistent Developer ID signatures should pass: \(error.localizedDescription)") }
    let mixedXray = adHocXray
    do {
        try validateCodeSignatureIdentities(app: devApp, helper: devHelper, xray: mixedXray)
        check(false, "mixed Developer ID and ad-hoc signatures must be rejected")
    } catch is CodeSignatureIdentityError {
        check(true, "codesign validation rejects mixed ad-hoc/Developer ID components")
    } catch { check(false, "mixed signing threw unexpected error") }

    // Helper update status adoption (launch/refresh while an update is running).
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .downloading, targetVersion: "0.10.2"),
                                  installedVersion: "0.10.1")
            == .adoptActive(phase: .downloading, targetVersion: "0.10.2", message: nil),
          "app adopts an in-progress helper download after relaunch/refresh")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .restartingHelper, targetVersion: "0.10.2",
                                                  message: "Installed Tailbar v0.10.2; restarting helper…"),
                                  installedVersion: "0.10.1")
            == .adoptActive(phase: .restartingHelper, targetVersion: "0.10.2",
                            message: "Installed Tailbar v0.10.2; restarting helper…"),
          "app adopts restarting-helper progress during helper restart")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .installed, targetVersion: "0.10.2"),
                                  installedVersion: "0.10.2")
            == .installedCurrent(targetVersion: "0.10.2"),
          "installed status matching current app version resets/finishes update state")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .installed, targetVersion: "0.10.2"),
                                  installedVersion: "0.10.1")
            == .installedNeedsRelaunch(targetVersion: "0.10.2"),
          "installed status for a newer target relaunches the old running app")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .installed, targetVersion: "0.10.0"),
                                  installedVersion: "0.10.2")
            == .installedCurrent(targetVersion: "0.10.2"),
          "stale installed status older than the app resets instead of relaunching")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .failed, error: "checksum mismatch"),
                                  installedVersion: "0.10.1") == .failed("checksum mismatch"),
          "failed helper status surfaces its error in the app")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .idle), installedVersion: "0.10.1") == .ignore,
          "idle helper status is ignored")

    // External inline-update relaunch command: waits for the old PID, escalates
    // after a grace period and only then opens the new app (with -n fallback).
    let relaunchCommand = makeAppRelaunchShellCommand(oldPID: 43210)
    check(relaunchCommand.contains("old_pid=43210"), "relaunch command embeds the old app PID")
    check(relaunchCommand.contains("/bin/kill -0 \"$old_pid\""), "relaunch command waits for the old PID to exit")
    check(relaunchCommand.contains("/bin/sleep 0.1") &&
          relaunchCommand.contains("-lt 100") &&
          TailbarRelaunchPolicy.maxWaitTicks == 100 &&
          TailbarRelaunchPolicy.terminateAtTick == 30 &&
          TailbarRelaunchPolicy.killAtTick == 50,
          "relaunch command polls every 0.1s up to 10s with SIGTERM at 3s and SIGKILL at 5s")
    let termRange = relaunchCommand.range(of: "/bin/kill -TERM \"$old_pid\"")
    let killRange = relaunchCommand.range(of: "/bin/kill -KILL \"$old_pid\"")
    let openRange = relaunchCommand.range(of: "/usr/bin/open -a \"$app\"")
    check(termRange != nil && killRange != nil && openRange != nil &&
          termRange!.lowerBound < killRange!.lowerBound &&
          killRange!.lowerBound < openRange!.lowerBound,
          "relaunch command sends SIGTERM then SIGKILL before opening the new app")
    check(relaunchCommand.contains("app='/Applications/Tailbar.app'") &&
          relaunchCommand.contains("/usr/bin/open -n -a \"$app\""),
          "relaunch command opens /Applications/Tailbar.app with -n only as fallback")
    let customRelaunch = makeAppRelaunchShellCommand(oldPID: 7, appBundlePath: "/Apps/It's Tailbar.app")
    check(customRelaunch.contains("app='/Apps/It'\\''s Tailbar.app'"),
          "relaunch command shell-quotes an app path with an apostrophe")

    // Stale Tailbar.app recovery parsing/selection (helper startup migration
    // from v0.10.2 and older updater relaunch bugs).
    var gmtCalendar = Calendar(identifier: .gregorian)
    gmtCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func gmtEpoch(_ year: Int, _ month: Int, _ day: Int,
                  _ hour: Int, _ minute: Int, _ second: Int) -> TimeInterval {
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour, minute: minute, second: second)
        return gmtCalendar.date(from: components)!.timeIntervalSince1970
    }
    let samplePS = """
        101   501 Wed Dec 16 13:50:00 2026 /Applications/Tailbar.app/Contents/MacOS/Tailbar
        202   501 Wed Dec 16 13:58:08 2026 /Applications/Tailbar.app/Contents/MacOS/Tailbar
        303   501 Wed Dec 16 13:55:40 2026 /Applications/Tailbar.app.backup-update-20261216-135539-aaaaaaaa/Contents/MacOS/Tailbar
        404     0 Wed Dec 16 13:40:00 2026 /Library/PrivilegedHelperTools/app.tailbar.helper/TailbarHelper
        505   501 Wed Dec 16 13:55:41 2026 /Users/some user/My Tailbar.app/Contents/MacOS/Tailbar
        606   501 Wed Dec 16 13:40:00 2026 /usr/local/bin/Tailbar
        malformed line
        """
    let parsedProcesses = parseTailbarProcessList(samplePS, timeZone: TimeZone(secondsFromGMT: 0)!)
    check(parsedProcesses.count == 6, "process list parser skips malformed lines and parses fields")
    check(parsedProcesses.first?.pid == 101 && parsedProcesses.first?.uid == 501 &&
          parsedProcesses.first?.startedAt == gmtEpoch(2026, 12, 16, 13, 50, 0) &&
          parsedProcesses.first?.executablePath == "/Applications/Tailbar.app/Contents/MacOS/Tailbar",
          "process list parser reads pid/uid/lstart and executable path")
    check(parsedProcesses.contains { $0.pid == 505 && $0.executablePath == "/Users/some user/My Tailbar.app/Contents/MacOS/Tailbar" },
          "process list parser preserves executable paths containing spaces")
    let installedAt = gmtEpoch(2026, 12, 16, 13, 55, 43)
    let currentAppPath = "/Applications/Tailbar.app/Contents/MacOS/Tailbar"
    let emptyEvaluation = selectStaleTailbarAppProcesses(
        processes: [],
        currentAppExecutablePath: currentAppPath,
        installedAt: installedAt,
        ownPID: 999
    )
    check(emptyEvaluation.stale.isEmpty && !emptyEvaluation.currentAppRunning,
          "stale-app selection returns empty when no Tailbar process is running")
    let freshOnly = selectStaleTailbarAppProcesses(
        processes: [TailbarAppProcess(pid: 202, uid: 501, startedAt: gmtEpoch(2026, 12, 16, 13, 58, 8),
                                      executablePath: currentAppPath)],
        currentAppExecutablePath: currentAppPath,
        installedAt: installedAt,
        ownPID: 999
    )
    check(freshOnly.stale.isEmpty && freshOnly.currentAppRunning,
          "current-app process started after updatedAt is not stale (live v0.10.2 state)")
    let staleEvaluation = selectStaleTailbarAppProcesses(
        processes: parsedProcesses,
        currentAppExecutablePath: currentAppPath,
        installedAt: installedAt,
        ownPID: 999
    )
    check(staleEvaluation.stale.map(\.pid) == [101, 303, 505],
          "old pre-update process and processes from other/backup bundle paths are stale")
    check(staleEvaluation.currentAppRunning,
          "new current-app process after updatedAt is recognized as already running")
    check(selectStaleTailbarAppProcesses(
        processes: [
            TailbarAppProcess(pid: 303, uid: 501, startedAt: gmtEpoch(2026, 12, 16, 13, 58, 9),
                              executablePath: "/Applications/Tailbar.app.backup-update-x/Contents/MacOS/Tailbar"),
        ],
        currentAppExecutablePath: currentAppPath,
        installedAt: installedAt,
        ownPID: 999
    ).stale.map(\.pid) == [303],
          "process from a different bundle path is stale even if started after updatedAt")
    let ignored = selectStaleTailbarAppProcesses(
        processes: [
            TailbarAppProcess(pid: 1, uid: 0, startedAt: 1, executablePath: currentAppPath),
            TailbarAppProcess(pid: 999, uid: 0, startedAt: 1, executablePath: currentAppPath),
            TailbarAppProcess(pid: 404, uid: 0, startedAt: 1,
                              executablePath: "/Library/PrivilegedHelperTools/app.tailbar.helper/TailbarHelper"),
            TailbarAppProcess(pid: 405, uid: 0, startedAt: 1,
                              executablePath: "/Applications/Tailbar.app/Contents/Library/HelperTools/xray"),
            TailbarAppProcess(pid: 606, uid: 501, startedAt: 1, executablePath: "/usr/local/bin/Tailbar"),
            TailbarAppProcess(pid: 607, uid: 501, startedAt: 1, executablePath: "/bin/sh"),
        ],
        currentAppExecutablePath: currentAppPath,
        installedAt: installedAt,
        ownPID: 999
    )
    check(ignored.stale.isEmpty && !ignored.currentAppRunning,
          "stale-app selection ignores helper/xray/shells/other binaries/own PID and pid 1")
    let ownPIDOld = selectStaleTailbarAppProcesses(
        processes: [TailbarAppProcess(pid: 777, uid: 0, startedAt: installedAt - 100,
                                      executablePath: currentAppPath)],
        currentAppExecutablePath: currentAppPath,
        installedAt: installedAt,
        ownPID: 777
    )
    check(ownPIDOld.stale.isEmpty,
          "stale-app selection never kills the helper's own PID even with a matching path")
    check(shouldRunStaleAppRecoveryAfterStartup(
        status: AppUpdateStatus(phase: .installed, targetVersion: "0.10.2", updatedAt: installedAt),
        currentAppVersion: "0.10.2"
    ), "stale-app recovery runs on startup for installed status matching the current app version")
    check(!shouldRunStaleAppRecoveryAfterStartup(
        status: AppUpdateStatus(phase: .installed, targetVersion: "0.10.2", updatedAt: installedAt),
        currentAppVersion: "0.10.1"
    ), "stale-app recovery skips installed status when installed app version does not match target")
    check(!shouldRunStaleAppRecoveryAfterStartup(
        status: AppUpdateStatus(phase: .installed, targetVersion: "0.10.2", updatedAt: nil),
        currentAppVersion: "0.10.2"
    ), "stale-app recovery skips installed status without an updatedAt timestamp")
    check(!shouldRunStaleAppRecoveryAfterStartup(
        status: AppUpdateStatus(phase: .failed, targetVersion: "0.10.2", updatedAt: installedAt),
        currentAppVersion: "0.10.2"
    ), "stale-app recovery skips failed status")
}

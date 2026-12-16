import Darwin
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
          "failed helper status without target surfaces its error in the app")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .failed, targetVersion: "0.10.3",
                                                  error: "Downloaded Tailbar.app at /x is not owned by root"),
                                  installedVersion: "0.10.4") == .ignore,
          "stale failed status for an older target is ignored when a newer app is installed")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .failed, targetVersion: "0.10.4",
                                                  error: "Downloaded Tailbar.app at /x is not owned by root"),
                                  installedVersion: "0.10.4") == .ignore,
          "stale failed status for the installed target version is ignored")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .failed, targetVersion: "0.10.5",
                                                  error: "Downloaded Tailbar.app at /x is not owned by root"),
                                  installedVersion: "0.10.4")
            == .failed("Downloaded Tailbar.app at /x is not owned by root"),
          "failed status for a newer target still surfaces its error")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .failed, targetVersion: "not-a-version",
                                                  error: "checksum mismatch"),
                                  installedVersion: "0.10.4") == .failed("checksum mismatch"),
          "failed status with invalid target version stays visible")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .failed, targetVersion: "0.10.3", error: "  "),
                                  installedVersion: "0.10.4") == .ignore,
          "stale failed status is ignored even without an error message")
    check(classifyAppUpdateStatus(AppUpdateStatus(phase: .idle), installedVersion: "0.10.1") == .ignore,
          "idle helper status is ignored")

    // Helper startup cleanup classification for stale failed statuses.
    check(shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: "0.10.3",
                                             currentAppVersion: "0.10.4", hasJournal: false),
          "stale failed status target 0.10.3 is cleared when 0.10.4 is installed")
    check(shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: "0.10.4",
                                             currentAppVersion: "0.10.4", hasJournal: false),
          "stale failed status target equal to installed version is cleared")
    check(!shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: "0.10.5",
                                              currentAppVersion: "0.10.4", hasJournal: false),
          "fresh failed status for a newer target is kept")
    check(!shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: nil,
                                              currentAppVersion: "0.10.4", hasJournal: false) &&
          !shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: "bad",
                                              currentAppVersion: "0.10.4", hasJournal: false) &&
          !shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: "0.10.3",
                                              currentAppVersion: nil, hasJournal: false),
          "failed status without comparable target/installed versions is kept conservatively")
    check(!shouldClearStaleFailedUpdateStatus(phase: .failed, targetVersion: "0.10.3",
                                              currentAppVersion: "0.10.4", hasJournal: true),
          "retained recovery journal blocks stale failed status cleanup")
    check(!shouldClearStaleFailedUpdateStatus(phase: .idle, targetVersion: "0.10.3",
                                              currentAppVersion: "0.10.4", hasJournal: false) &&
          !shouldClearStaleFailedUpdateStatus(phase: .installed, targetVersion: "0.10.3",
                                              currentAppVersion: "0.10.4", hasJournal: false) &&
          !shouldClearStaleFailedUpdateStatus(phase: .installing, targetVersion: "0.10.3",
                                              currentAppVersion: "0.10.4", hasJournal: false) &&
          !shouldClearStaleFailedUpdateStatus(phase: .restartingHelper, targetVersion: "0.10.3",
                                              currentAppVersion: "0.10.4", hasJournal: false),
          "stale failed cleanup only applies to failed status and leaves recovery phases alone")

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

    // Downloaded update tree ownership normalization/validation (root-mode bug
    // from v0.10.2/v0.10.3: ditto preserved non-root ZIP uid and root checks failed).
    do {
        let (fs, tree) = makeMockExtractedTree()
        let rootEnv = fs.environment(euid: 0)
        var beforeDirError = ""
        do {
            _ = try requireUpdateDirectoryNotSymlink(path: tree.app,
                                                     description: "Downloaded Tailbar.app",
                                                     environment: rootEnv)
            check(false, "simulated root must reject non-root-owned extracted Tailbar.app before normalization")
        } catch let error as UpdateOwnershipError {
            beforeDirError = error.localizedDescription
        } catch {
            check(false, "unexpected error type before normalization: \(error)")
        }
        check(beforeDirError == "Downloaded Tailbar.app at \(tree.app) is not owned by root",
              "simulated root reports clear root-ownership error for extracted dir before normalization")
        var beforeFileError = ""
        do {
            _ = try requireUpdateRegularFileNotSymlink(path: tree.infoPlist,
                                                       description: "Tailbar.app Info.plist",
                                                       environment: rootEnv)
            check(false, "simulated root must reject non-root-owned nested extracted file before normalization")
        } catch let error as UpdateOwnershipError {
            beforeFileError = error.localizedDescription
        } catch {
            check(false, "unexpected error type for nested file before normalization: \(error)")
        }
        check(beforeFileError == "Tailbar.app Info.plist at \(tree.infoPlist) is not owned by root",
              "simulated root reports clear root-ownership error for nested extracted file before normalization")

        do {
            let originalModes = fs.entries.mapValues(\.mode)
            let result = try normalizeExtractedUpdateTree(rootPath: tree.root,
                                                          description: "Downloaded update archive",
                                                          environment: rootEnv)
            check(result.entryCount == fs.entries.count &&
                  result.ownershipChangeCount == fs.entries.count &&
                  fs.chownCalls.count == fs.entries.count,
                  "simulated root normalizes every non-root-owned directory and file in extracted tree")
            check(fs.entries.values.allSatisfy { $0.ownerUID == 0 && $0.groupGID == 0 } &&
                  fs.chownArguments.allSatisfy { $0.uid == 0 && $0.gid == 0 },
                  "normalized extracted entries become uid 0/gid 0 (root:wheel)")
            check(fs.entries[tree.executable]?.mode == 0o755 &&
                  ((fs.entries[tree.executable]?.mode ?? 0) & 0o111) != 0 &&
                  fs.entries[tree.infoPlist]?.mode == 0o644 &&
                  fs.entries.allSatisfy { originalModes[$0.key] == $0.value.mode },
                  "ownership normalization preserves executable and permission bits")
            _ = try requireUpdateDirectoryNotSymlink(path: tree.app,
                                                     description: "Downloaded Tailbar.app",
                                                     environment: rootEnv)
            let executableInfo = try requireUpdateRegularFileNotSymlink(path: tree.executable,
                                                                        description: "Tailbar executable",
                                                                        environment: rootEnv)
            check(executableInfo.type == .regularFile &&
                  executableInfo.ownerUID == 0 &&
                  (executableInfo.mode & 0o111) != 0,
                  "root-mode requireDirectory/requireRegularFile checks pass after normalization")
        } catch {
            check(false, "root-mode normalization/validation failed: \(error.localizedDescription)")
        }
    }

    do {
        let (fs, tree) = makeMockExtractedTree(uid: 501, gid: 20)
        let nonRootEnv = fs.environment(euid: 501)
        do {
            let result = try normalizeExtractedUpdateTree(rootPath: tree.root,
                                                          description: "Downloaded update archive",
                                                          environment: nonRootEnv)
            check(result.entryCount == fs.entries.count &&
                  result.ownershipChangeCount == 0 &&
                  fs.chownCalls.isEmpty &&
                  fs.entries.values.allSatisfy { $0.ownerUID == 501 && $0.groupGID == 20 },
                  "non-root normalization leaves ownership untouched and never calls chown")
            _ = try requireUpdateDirectoryNotSymlink(path: tree.app,
                                                     description: "Downloaded Tailbar.app",
                                                     environment: nonRootEnv)
            _ = try requireUpdateRegularFileNotSymlink(path: tree.infoPlist,
                                                       description: "Tailbar.app Info.plist",
                                                       environment: nonRootEnv)
            check(true, "non-root require checks still accept extracted tree without ownership checks")
        } catch {
            check(false, "non-root normalization/validation failed: \(error.localizedDescription)")
        }
    }

    do {
        let fs = MockUpdateOwnershipFileSystem()
        let root = "/tmp/tailbar-work/extracted"
        let app = root + "/Tailbar.app"
        let contents = app + "/Contents"
        let link = contents + "/EvilLink"
        let target = "/tmp/outside-target"
        fs.addDirectory(root)
        fs.addDirectory(app, parent: root)
        fs.addDirectory(contents, parent: app)
        fs.addFile(link, parent: contents, kind: .symlink, uid: 501, gid: 20, mode: 0o777)
        fs.entries[target] = UpdatePathEntryInfo(type: .regularFile, ownerUID: 501, groupGID: 20, mode: 0o644)
        var symlinkError = ""
        do {
            _ = try normalizeExtractedUpdateTree(rootPath: root,
                                                 description: "Downloaded update archive",
                                                 environment: fs.environment(euid: 0))
            check(false, "symlink inside extracted tree must be rejected")
        } catch let error as UpdateOwnershipError {
            symlinkError = error.localizedDescription
        } catch {
            check(false, "symlink rejection threw unexpected error: \(error)")
        }
        check(symlinkError.contains("symbolic link") && symlinkError.contains(link),
              "symlink rejection reports the offending path")
        check(fs.chownCalls.isEmpty && fs.entries[target]?.ownerUID == 501,
              "symlink preflight rejects before any chown and does not follow or chown the target")
        var nonRootSymlinkError = ""
        do {
            _ = try normalizeExtractedUpdateTree(rootPath: root,
                                                 description: "Downloaded update archive",
                                                 environment: fs.environment(euid: 501))
            check(false, "symlink inside extracted tree must also be rejected in non-root mode")
        } catch let error as UpdateOwnershipError {
            nonRootSymlinkError = error.localizedDescription
        } catch {
            check(false, "non-root symlink rejection threw unexpected error: \(error)")
        }
        check(nonRootSymlinkError.contains("symbolic link"),
              "symlink structural rejection is not disabled outside root mode")
    }

    do {
        let fs = MockUpdateOwnershipFileSystem()
        let root = "/tmp/tailbar-work/extracted"
        let app = root + "/Tailbar.app"
        let special = root + "/SuspiciousFIFO"
        fs.addDirectory(root)
        fs.addDirectory(app, parent: root)
        fs.addFile(special, parent: root, kind: .other, uid: 501, gid: 20, mode: 0o644)
        var specialError = ""
        do {
            _ = try normalizeExtractedUpdateTree(rootPath: root,
                                                 description: "Downloaded update archive",
                                                 environment: fs.environment(euid: 0))
            check(false, "special file inside extracted tree must be rejected")
        } catch let error as UpdateOwnershipError {
            specialError = error.localizedDescription
        } catch {
            check(false, "special file rejection threw unexpected error: \(error)")
        }
        check(specialError.contains("unsupported special file") && specialError.contains(special),
              "special file rejection reports the offending path")
        check(fs.chownCalls.isEmpty,
              "special file preflight rejects before changing ownership")
    }

    do {
        let (fs, tree) = makeMockExtractedTree()
        fs.failChownPath = tree.executable
        var chownError = ""
        do {
            _ = try normalizeExtractedUpdateTree(rootPath: tree.root,
                                                 description: "Downloaded update archive",
                                                 environment: fs.environment(euid: 0))
            check(false, "chown failure must abort root normalization")
        } catch let error as UpdateOwnershipError {
            chownError = error.localizedDescription
        } catch {
            check(false, "chown failure threw unexpected error: \(error)")
        }
        check(chownError.contains("Could not set root ownership") && chownError.contains(tree.executable),
              "chown failure aborts normalization and reports the path")
    }

    // Existing /Applications/Tailbar.app ownership (v0.10.4/v0.10.5 bug):
    // manual installers create the app bundle owned by the console user while
    // only helper files/plist are root-owned. The root helper must accept that
    // real directory for replacement without weakening root checks elsewhere.
    do {
        let fs = MockUpdateOwnershipFileSystem()
        let apps = "/Applications"
        let app = "/Applications/Tailbar.app"
        fs.addDirectory(apps, uid: 0, gid: 0, mode: 0o755)
        fs.addDirectory(app, parent: apps, uid: 501, gid: 20, mode: 0o755)
        let rootEnv = fs.environment(euid: 0)
        do {
            let info = try requireExistingAppDirectoryNotSymlink(path: app, environment: rootEnv)
            check(info.type == .directory && info.ownerUID == 501 && info.groupGID == 20,
                  "simulated root accepts existing non-root-owned /Applications/Tailbar.app directory")
        } catch {
            check(false, "simulated root rejected existing user-owned /Applications/Tailbar.app: \(error.localizedDescription)")
        }
        var strictError = ""
        do {
            _ = try requireUpdateDirectoryNotSymlink(path: app,
                                                     description: "Existing Tailbar.app",
                                                     environment: rootEnv)
            check(false, "strict root directory check must still reject a non-root-owned directory")
        } catch let error as UpdateOwnershipError {
            strictError = error.localizedDescription
        } catch {
            check(false, "strict root directory rejection threw unexpected error: \(error)")
        }
        check(strictError == "Existing Tailbar.app at \(app) is not owned by root",
              "default strict root directory check still reports root-ownership error")

        fs.entries[app]?.ownerUID = 0
        fs.entries[app]?.groupGID = 0
        do {
            let info = try requireExistingAppDirectoryNotSymlink(path: app, environment: rootEnv)
            check(info.type == .directory && info.ownerUID == 0,
                  "simulated root also accepts root-owned existing /Applications/Tailbar.app (in-app upgrade path)")
        } catch {
            check(false, "simulated root rejected root-owned existing /Applications/Tailbar.app: \(error.localizedDescription)")
        }
    }

    do {
        let cases: [(String, (MockUpdateOwnershipFileSystem) -> Void, String)] = [
            ("missing", { _ in }, "is missing, not a directory, or a symbolic link"),
            ("symlink", { fs in
                fs.addFile("/Applications/Tailbar.app", parent: "/Applications",
                           kind: .symlink, uid: 501, gid: 20, mode: 0o777)
            }, "is missing, not a directory, or a symbolic link"),
            ("regular file", { fs in
                fs.addFile("/Applications/Tailbar.app", parent: "/Applications",
                           kind: .regularFile, uid: 501, gid: 20, mode: 0o755)
            }, "is missing, not a directory, or a symbolic link"),
            ("special file", { fs in
                fs.addFile("/Applications/Tailbar.app", parent: "/Applications",
                           kind: .other, uid: 501, gid: 20, mode: 0o755)
            }, "is missing, not a directory, or a symbolic link"),
        ]
        for (label, configure, expected) in cases {
            let fs = MockUpdateOwnershipFileSystem()
            fs.addDirectory("/Applications", uid: 0, gid: 0, mode: 0o755)
            configure(fs)
            var message = ""
            do {
                _ = try requireExistingAppDirectoryNotSymlink(path: "/Applications/Tailbar.app",
                                                              environment: fs.environment(euid: 0))
                check(false, "simulated root must reject \(label) existing Tailbar.app path")
            } catch let error as UpdateOwnershipError {
                message = error.localizedDescription
            } catch {
                check(false, "existing Tailbar.app \(label) rejection threw unexpected error: \(error)")
            }
            check(message == "Existing Tailbar.app at /Applications/Tailbar.app \(expected)",
                  "simulated root rejects \(label) existing Tailbar.app with clear error")
        }

        let fs = MockUpdateOwnershipFileSystem()
        fs.addDirectory("/Applications", uid: 0, gid: 0, mode: 0o755)
        fs.addDirectory("/Applications/Other.app", parent: "/Applications",
                        uid: 501, gid: 20, mode: 0o755)
        fs.addDirectory("/Applications/Tailbar.app", parent: "/Applications",
                        uid: 501, gid: 20, mode: 0o755)
        var wrongPathError = ""
        do {
            _ = try requireExistingAppDirectoryNotSymlink(path: "/Applications/Other.app",
                                                          environment: fs.environment(euid: 0))
            check(false, "existing app validation must reject an unexpected bundle path")
        } catch let error as UpdateOwnershipError {
            wrongPathError = error.localizedDescription
        } catch {
            check(false, "unexpected bundle path rejection threw unexpected error: \(error)")
        }
        check(wrongPathError.contains("not an expected absolute Tailbar.app bundle path"),
              "existing app validation rejects unexpected bundle paths")
        var nonStandardPathError = ""
        do {
            _ = try requireExistingAppDirectoryNotSymlink(path: "/Applications/./Tailbar.app",
                                                          environment: fs.environment(euid: 0))
            check(false, "existing app validation must reject non-standardized bundle path")
        } catch let error as UpdateOwnershipError {
            nonStandardPathError = error.localizedDescription
        } catch {
            check(false, "non-standard bundle path rejection threw unexpected error: \(error)")
        }
        check(nonStandardPathError.contains("not an expected absolute Tailbar.app bundle path"),
              "existing app validation rejects non-standardized bundle paths")
    }

    do {
        let (fs, tree) = makeMockExtractedTree(uid: 501, gid: 20)
        let staged = "/tmp/tailbar-work/work-test/staged-Tailbar.app"
        fs.addDirectory(staged, uid: 501, gid: 20, mode: 0o755)
        let rootEnv = fs.environment(euid: 0)
        func expectRootError(_ body: () throws -> Void, _ expected: String, _ message: String) {
            var errorMessage = ""
            do {
                try body()
                check(false, message)
            } catch let error as UpdateOwnershipError {
                errorMessage = error.localizedDescription
            } catch {
                check(false, "\(message): unexpected error \(error)")
            }
            check(errorMessage == expected, message)
        }
        expectRootError({
            _ = try requireUpdateDirectoryNotSymlink(path: tree.app,
                                                     description: "Downloaded Tailbar.app",
                                                     environment: rootEnv)
        }, "Downloaded Tailbar.app at \(tree.app) is not owned by root",
           "root strict check still rejects non-root-owned extracted Tailbar.app")
        expectRootError({
            _ = try requireUpdateDirectoryNotSymlink(path: staged,
                                                     description: "Staged Tailbar.app",
                                                     environment: rootEnv)
        }, "Staged Tailbar.app at \(staged) is not owned by root",
           "root strict check still rejects non-root-owned staged Tailbar.app")
        expectRootError({
            _ = try requireUpdateRegularFileNotSymlink(path: tree.executable,
                                                       description: "Staged update file",
                                                       environment: rootEnv)
        }, "Staged update file at \(tree.executable) is not owned by root",
           "root strict check still rejects non-root-owned helper/extracted file")
    }

    check(!shouldSkipInAppBackupPrune(ownerUID: 501, effectiveUID: 0) &&
          !shouldSkipInAppBackupPrune(ownerUID: 0, effectiveUID: 501) &&
          !shouldSkipInAppBackupPrune(ownerUID: 501, effectiveUID: 501) &&
          shouldSkipInAppBackupPrune(ownerUID: 501, effectiveUID: 502),
          "root helper prunes user-owned backup-update-* dirs while non-root keeps ownership guard")

    runUpdaterOwnershipTempIntegrationTests()
    runUpdaterExistingAppOwnershipTempIntegrationTests()
    runHelperStartupStaleFailedStatusTempIntegrationTests()
}

private struct MockExtractedTreePaths {
    let root: String
    let app: String
    let infoPlist: String
    let executable: String
}

private final class MockUpdateOwnershipFileSystem {
    var entries: [String: UpdatePathEntryInfo] = [:]
    var children: [String: [String]] = [:]
    var chownCalls: [String] = []
    var chownArguments: [(uid: UInt32, gid: UInt32)] = []
    var failChownPath: String?

    func addDirectory(_ path: String,
                      parent: String? = nil,
                      uid: UInt32 = 501,
                      gid: UInt32 = 20,
                      mode: mode_t = 0o755) {
        entries[path] = UpdatePathEntryInfo(type: .directory, ownerUID: uid, groupGID: gid, mode: mode)
        if children[path] == nil { children[path] = [] }
        if let parent {
            children[parent, default: []].append((path as NSString).lastPathComponent)
        }
    }

    func addFile(_ path: String,
                 parent: String,
                 kind: UpdatePathEntryType = .regularFile,
                 uid: UInt32 = 501,
                 gid: UInt32 = 20,
                 mode: mode_t = 0o644) {
        entries[path] = UpdatePathEntryInfo(type: kind, ownerUID: uid, groupGID: gid, mode: mode)
        children[parent, default: []].append((path as NSString).lastPathComponent)
    }

    func environment(euid: UInt32) -> UpdateOwnershipEnvironment {
        UpdateOwnershipEnvironment(
            effectiveUID: { euid },
            entryInfo: { [weak self] path in self?.entries[path] },
            directoryEntries: { [weak self] path in self?.children[path] },
            setOwner: { [weak self] path, uid, gid in
                guard let self else { return -1 }
                self.chownCalls.append(path)
                self.chownArguments.append((uid, gid))
                if self.failChownPath == path { return -1 }
                guard self.entries[path] != nil else { return -1 }
                self.entries[path]?.ownerUID = uid
                self.entries[path]?.groupGID = gid
                return 0
            }
        )
    }
}

private func makeMockExtractedTree(
    uid: UInt32 = 501,
    gid: UInt32 = 20
) -> (MockUpdateOwnershipFileSystem, MockExtractedTreePaths) {
    let fs = MockUpdateOwnershipFileSystem()
    let root = "/tmp/tailbar-work/extracted"
    let app = root + "/Tailbar.app"
    let contents = app + "/Contents"
    let macOS = contents + "/MacOS"
    let resources = contents + "/Resources"
    let helperResources = resources + "/Helper"
    let helperTools = contents + "/Library/HelperTools"
    let executable = macOS + "/Tailbar"
    let infoPlist = contents + "/Info.plist"
    let helper = helperTools + "/TailbarHelper"
    let xray = helperTools + "/xray"
    let wrapper = helperResources + "/tailscaled-wrapper.sh"
    let plistTemplate = helperResources + "/app.tailbar.helperd.plist"
    fs.addDirectory(root, uid: uid, gid: gid, mode: 0o700)
    fs.addDirectory(app, parent: root, uid: uid, gid: gid)
    fs.addDirectory(contents, parent: app, uid: uid, gid: gid)
    fs.addDirectory(macOS, parent: contents, uid: uid, gid: gid)
    fs.addFile(executable, parent: macOS, uid: uid, gid: gid, mode: 0o755)
    fs.addFile(infoPlist, parent: contents, uid: uid, gid: gid, mode: 0o644)
    fs.addDirectory(resources, parent: contents, uid: uid, gid: gid)
    fs.addDirectory(helperResources, parent: resources, uid: uid, gid: gid)
    fs.addFile(wrapper, parent: helperResources, uid: uid, gid: gid, mode: 0o755)
    fs.addFile(plistTemplate, parent: helperResources, uid: uid, gid: gid, mode: 0o644)
    fs.addDirectory(contents + "/Library", parent: contents, uid: uid, gid: gid)
    fs.addDirectory(helperTools, parent: contents + "/Library", uid: uid, gid: gid)
    fs.addFile(helper, parent: helperTools, uid: uid, gid: gid, mode: 0o755)
    fs.addFile(xray, parent: helperTools, uid: uid, gid: gid, mode: 0o755)
    let paths = MockExtractedTreePaths(root: root, app: app, infoPlist: infoPlist, executable: executable)
    return (fs, paths)
}

private final class MockUpdateOwnershipOverlay {
    var overrides: [String: (uid: UInt32, gid: UInt32)] = [:]
    var chownCalls: [String] = []

    func environment(euid: UInt32) -> UpdateOwnershipEnvironment {
        let system = UpdateOwnershipEnvironment.system
        return UpdateOwnershipEnvironment(
            effectiveUID: { euid },
            entryInfo: { [weak self] path in
                guard var info = system.entryInfo(path) else { return nil }
                if let owner = self?.overrides[path] {
                    info.ownerUID = owner.uid
                    info.groupGID = owner.gid
                }
                return info
            },
            directoryEntries: { path in system.directoryEntries(path) },
            setOwner: { [weak self] path, uid, gid in
                self?.chownCalls.append(path)
                self?.overrides[path] = (uid, gid)
                return 0
            }
        )
    }
}

private func runUpdaterOwnershipTempIntegrationTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }
    func runTool(_ executable: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    let fm = FileManager.default
    let base = fm.temporaryDirectory
        .appendingPathComponent("tailbar-updater-ownership-\(UUID().uuidString)", isDirectory: true)
    do {
        try fm.createDirectory(at: base, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
    } catch {
        check(false, "temp integration fixture could not create temp directory: \(error.localizedDescription)")
        return
    }
    defer { try? fm.removeItem(at: base) }

    do {
        let srcApp = base.appendingPathComponent("src/Tailbar.app", isDirectory: true)
        let contents = srcApp.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let helperResources = contents.appendingPathComponent("Resources/Helper", isDirectory: true)
        let helperTools = contents.appendingPathComponent("Library/HelperTools", isDirectory: true)
        for directory in [macOS, helperResources, helperTools] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o755])
        }
        let executableData = Data("#!/bin/sh\necho tailbar-updater-ownership-fixture\n".utf8)
        let executableURL = macOS.appendingPathComponent("Tailbar")
        try executableData.write(to: executableURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        let infoURL = contents.appendingPathComponent("Info.plist")
        let infoData = Data("<plist version=\"1.0\"><dict><key>CFBundleShortVersionString</key><string>0.10.4</string></dict></plist>".utf8)
        try infoData.write(to: infoURL)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: infoURL.path)
        let helperURL = helperTools.appendingPathComponent("TailbarHelper")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: helperURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        let plistURL = helperResources.appendingPathComponent("app.tailbar.helperd.plist")
        try Data("plist\n".utf8).write(to: plistURL)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)

        let zipURL = base.appendingPathComponent("Tailbar-v0.10.4-macos-arm64.zip")
        let archiveStatus = runTool("/usr/bin/ditto",
                                    ["-c", "-k", "--keepParent", srcApp.path, zipURL.path])
        check(archiveStatus == 0 && fm.fileExists(atPath: zipURL.path),
              "temp integration: ditto archives non-root-owned fixture like a CI release ZIP")
        let extracted = base.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let extractStatus = runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, extracted.path])
        check(extractStatus == 0 && fm.fileExists(atPath: extracted.appendingPathComponent("Tailbar.app").path),
              "temp integration: ditto extracts archive into isolated private work directory")

        let extractedApp = extracted.appendingPathComponent("Tailbar.app").path
        let extractedExecutable = extractedApp + "/Contents/MacOS/Tailbar"
        let extractedInfo = extractedApp + "/Contents/Info.plist"
        let currentUID = UInt32(geteuid())
        let overlay = MockUpdateOwnershipOverlay()
        let simulatedRoot = overlay.environment(euid: 0)
        var beforeError = ""
        do {
            _ = try requireUpdateDirectoryNotSymlink(path: extractedApp,
                                                     description: "Downloaded Tailbar.app",
                                                     environment: simulatedRoot)
            check(false, "simulated root must reject real non-root-extracted fixture before normalization")
        } catch let error as UpdateOwnershipError {
            beforeError = error.localizedDescription
        } catch {
            check(false, "temp integration pre-normalization threw unexpected error: \(error)")
        }
        if currentUID != 0 {
            check(beforeError == "Downloaded Tailbar.app at \(extractedApp) is not owned by root",
                  "temp integration: simulated root reproduces v0.10.2/v0.10.3 ownership failure")
        } else {
            check(beforeError.isEmpty,
                  "temp integration: self-test running as root cannot reproduce non-root uid (pure mock covers it)")
        }

        do {
            let result = try normalizeExtractedUpdateTree(rootPath: extracted.path,
                                                          description: "Downloaded update archive",
                                                          environment: simulatedRoot)
            let overrides = overlay.overrides
            check(result.entryCount == overrides.count &&
                  result.ownershipChangeCount == overlay.chownCalls.count &&
                  overrides.values.allSatisfy { $0.uid == 0 && $0.gid == 0 } &&
                  overlay.chownCalls.contains(extractedApp) &&
                  overlay.chownCalls.contains(extractedExecutable) &&
                  overlay.chownCalls.contains(extractedInfo),
                  "temp integration: simulated root normalizes extracted archive tree to root:wheel")
            _ = try requireUpdateDirectoryNotSymlink(path: extractedApp,
                                                     description: "Downloaded Tailbar.app",
                                                     environment: simulatedRoot)
            let infoEntry = try requireUpdateRegularFileNotSymlink(path: extractedInfo,
                                                                   description: "Tailbar.app Info.plist",
                                                                   environment: simulatedRoot)
            let execEntry = try requireUpdateRegularFileNotSymlink(path: extractedExecutable,
                                                                   description: "Tailbar executable",
                                                                   environment: simulatedRoot)
            check(infoEntry.ownerUID == 0 && execEntry.ownerUID == 0 &&
                  (execEntry.mode & 0o111) != 0 && result.entryCount >= 8,
                  "temp integration: root-mode validation pipeline passes after normalization")
        } catch {
            check(false, "temp integration root normalization/validation failed: \(error.localizedDescription)")
        }

        let executableAfter = try Data(contentsOf: URL(fileURLWithPath: extractedExecutable))
        let attributesAfter = try fm.attributesOfItem(atPath: extractedExecutable)
        let permissionsAfter = (attributesAfter[.posixPermissions] as? NSNumber)?.intValue ?? 0
        check(executableAfter == executableData && (permissionsAfter & 0o111) != 0,
              "temp integration: normalization preserves extracted executable contents and mode")

        if currentUID != 0 {
            do {
                let systemResult = try normalizeExtractedUpdateTree(rootPath: extracted.path,
                                                                    description: "Downloaded update archive")
                _ = try requireUpdateDirectoryNotSymlink(path: extractedApp,
                                                         description: "Downloaded Tailbar.app")
                let execEntry = try requireUpdateRegularFileNotSymlink(path: extractedExecutable,
                                                                       description: "Tailbar executable")
                check(systemResult.ownershipChangeCount == 0 &&
                      execEntry.ownerUID == currentUID &&
                      (execEntry.mode & 0o111) != 0,
                      "temp integration: real non-root run leaves ownership untouched and validation passes")
            } catch {
                check(false, "temp integration real non-root run failed: \(error.localizedDescription)")
            }
        } else {
            check(true, "temp integration: real non-root run skipped because self-test runs as root")
        }

        try? fm.removeItem(at: base)
        check(!fm.fileExists(atPath: base.path),
              "temp integration: temp archive/extracted fixture is removed")
    } catch {
        check(false, "temp integration failed: \(error.localizedDescription)")
    }
}

private final class HelperUpdateLogCapture {
    var lines: [String] = []
}

private func runUpdaterExistingAppOwnershipTempIntegrationTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }
    func runTool(_ executable: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    final class SimulatedRootEnvironment {
        let system = UpdateOwnershipEnvironment.system
        let existingAppPath: String
        var existingAppOwnerUID: UInt32

        init(existingAppPath: String, existingAppOwnerUID: UInt32 = 501) {
            self.existingAppPath = existingAppPath
            self.existingAppOwnerUID = existingAppOwnerUID
        }

        func environment() -> UpdateOwnershipEnvironment {
            let system = self.system
            return UpdateOwnershipEnvironment(
                effectiveUID: { 0 },
                entryInfo: { [weak self] path in
                    guard let self, var info = system.entryInfo(path) else { return nil }
                    if path == self.existingAppPath {
                        info.ownerUID = self.existingAppOwnerUID
                        info.groupGID = 20
                    } else {
                        // Everything created by the simulated root helper
                        // (extracted/staged/helper/backup files) is root-owned.
                        info.ownerUID = 0
                        info.groupGID = 0
                    }
                    return info
                },
                directoryEntries: { path in system.directoryEntries(path) },
                setOwner: { _, _, _ in 0 }
            )
        }
    }

    let fm = FileManager.default
    let base = fm.temporaryDirectory
        .appendingPathComponent("tailbar-updater-existing-app-\(UUID().uuidString)", isDirectory: true)
    do {
        try fm.createDirectory(at: base, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
    } catch {
        check(false, "existing-app temp integration could not create temp directory: \(error.localizedDescription)")
        return
    }
    defer { try? fm.removeItem(at: base) }

    func writeFile(_ path: String, _ contents: String, mode: mode_t = 0o644) throws {
        let parent = (path as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: parent, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755])
        try Data(contents.utf8).write(to: URL(fileURLWithPath: path))
        try fm.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: path)
    }

    func readText(_ path: String) -> String? {
        guard let data = fm.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func writeStatus(_ status: AppUpdateStatus, to path: String) throws {
        let data = try JSONEncoder().encode(status)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    struct Fixture {
        let root: String
        let applications: String
        let app: String
        let appTarget: String?
        let helperDirectoryPath: String
        let helperPlistPath: String
        let updateDirectory: String
        let statusPath: String
        let journalPath: String
        let extractedApp: String
        let plan: [HelperInstallPlanItem]
    }

    func makeAppBundle(at app: String, version: String, marker: String) throws {
        try fm.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755])
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>Tailbar</string>
        <key>CFBundleIdentifier</key><string>app.tailbar.menubar</string>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        </dict></plist>
        """
        try writeFile(app + "/Contents/Info.plist", plist)
        let executable = app + "/Contents/MacOS/Tailbar"
        try fm.copyItem(atPath: "/usr/bin/true", toPath: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable)
        try writeFile(app + "/Contents/Resources/old-marker", marker)
    }

    func makeFixture(_ name: String, symlinkExistingApp: Bool = false) throws -> Fixture {
        let root = base.appendingPathComponent(name, isDirectory: true).path
        let applications = root + "/Applications"
        try fm.createDirectory(atPath: applications, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755])
        let app = applications + "/Tailbar.app"
        var appTarget: String?
        if symlinkExistingApp {
            let target = root + "/app-target/Tailbar.app"
            try makeAppBundle(at: target, version: "0.10.4", marker: "old-tailbar")
            try fm.createSymbolicLink(atPath: app, withDestinationPath: target)
            appTarget = target
        } else {
            try makeAppBundle(at: app, version: "0.10.4", marker: "old-tailbar")
        }

        let helperDirectoryPath = root + "/Library/PrivilegedHelperTools/app.tailbar.helper"
        try writeFile(helperDirectoryPath + "/TailbarHelper", "old-helper", mode: 0o755)
        let helperPlistPath = root + "/Library/LaunchDaemons/app.tailbar.helperd.plist"
        try writeFile(helperPlistPath, "old-plist")
        let updateDirectory = root + "/Library/Application Support/Tailbar/update"
        try fm.createDirectory(atPath: updateDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])

        let extractedApp = root + "/extracted/Tailbar.app"
        try makeAppBundle(at: extractedApp, version: "0.10.6", marker: "new-tailbar")
        let newHelper = extractedApp + "/Contents/Library/HelperTools/TailbarHelper"
        try fm.createDirectory(atPath: (newHelper as NSString).deletingLastPathComponent,
                               withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try fm.copyItem(atPath: "/usr/bin/true", toPath: newHelper)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: newHelper)
        let newPlist = extractedApp + "/Contents/Resources/Helper/app.tailbar.helperd.plist"
        try writeFile(newPlist, "new-plist")

        let signHelper = runTool("/usr/bin/codesign",
                                 ["--force", "--sign", "-", "--identifier", "app.tailbar.helper", newHelper])
        let signApp = runTool("/usr/bin/codesign",
                              ["--force", "--sign", "-", "--identifier", "app.tailbar.menubar", extractedApp])
        let verifyApp = runTool("/usr/bin/codesign",
                                ["--verify", "--deep", "--strict", extractedApp])
        check(signHelper == 0 && signApp == 0 && verifyApp == 0,
              "existing-app temp fixture: ad-hoc signed extracted Tailbar.app validates for staging")

        let plan = [
            HelperInstallPlanItem(
                sourceRelativePath: "Contents/Library/HelperTools/TailbarHelper",
                destinationPath: helperDirectoryPath + "/TailbarHelper",
                isExecutable: true
            ),
            HelperInstallPlanItem(
                sourceRelativePath: "Contents/Resources/Helper/app.tailbar.helperd.plist",
                destinationPath: helperPlistPath,
                isExecutable: false
            ),
        ]
        return Fixture(
            root: root,
            applications: applications,
            app: app,
            appTarget: appTarget,
            helperDirectoryPath: helperDirectoryPath,
            helperPlistPath: helperPlistPath,
            updateDirectory: updateDirectory,
            statusPath: updateDirectory + "/status.json",
            journalPath: updateDirectory + "/journal.json",
            extractedApp: extractedApp,
            plan: plan
        )
    }

    func makeUpdater(_ fixture: Fixture,
                     environment: UpdateOwnershipEnvironment,
                     logs: HelperUpdateLogCapture) -> HelperUpdater {
        HelperUpdater(
            appBundlePath: fixture.app,
            helperDirectoryPath: fixture.helperDirectoryPath,
            helperPlistPath: fixture.helperPlistPath,
            statusPath: fixture.statusPath,
            log: { logs.lines.append($0) },
            onRestartRequested: { _ in },
            reloadLaunchdPlist: { _, _ in },
            recoveryEnvironment: HelperStaleAppRecoveryEnvironment(
                startupDelay: 0,
                terminationGrace: 0,
                killGrace: 0,
                listProcesses: { [] },
                isProcessAlive: { _ in false },
                sendSignal: { _, _ in },
                consoleUserUID: { nil },
                launchApp: { _, _ in false },
                sleep: { _ in }
            ),
            ownershipEnvironment: environment
        )
    }

    do {
        let fixture = try makeFixture("install-success")
        let simulated = SimulatedRootEnvironment(existingAppPath: fixture.app)
        let rootEnv = simulated.environment()
        var oldStrictError = ""
        do {
            _ = try requireUpdateDirectoryNotSymlink(path: fixture.app,
                                                     description: "Existing Tailbar.app",
                                                     environment: rootEnv)
            check(false, "temp fixture: strict root check must reproduce old existing-app failure")
        } catch let error as UpdateOwnershipError {
            oldStrictError = error.localizedDescription
        } catch {
            check(false, "temp fixture old strict check threw unexpected error: \(error)")
        }
        check(oldStrictError == "Existing Tailbar.app at \(fixture.app) is not owned by root",
              "existing-app temp integration reproduces old root-ownership failure for user-owned app")

        let logs = HelperUpdateLogCapture()
        let updater = makeUpdater(fixture, environment: rootEnv, logs: logs)
        let workDir = fixture.updateDirectory + "/work-success"
        try fm.createDirectory(atPath: workDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        do {
            let journal = try updater.installUpdate(extractedApp: fixture.extractedApp,
                                                    plan: fixture.plan,
                                                    workDir: workDir,
                                                    targetVersion: "0.10.6")
            guard let backupPath = journal.backupAppPath else {
                check(false, "existing-app temp integration: journal has no backup app path")
                return
            }
            check(journal.appExistedBefore &&
                  backupPath.hasPrefix(fixture.app + TailbarUpdateConstants.inAppBackupInfix),
                  "user-owned existing app update records backup path")
            check(readText(fixture.app + "/Contents/Info.plist")?.contains("<string>0.10.6</string>") == true &&
                  readText(fixture.app + "/Contents/Resources/old-marker") == "new-tailbar",
                  "user-owned existing app is replaced by staged root-owned v0.10.6 app")
            check(readText(backupPath + "/Contents/Info.plist")?.contains("<string>0.10.4</string>") == true &&
                  readText(backupPath + "/Contents/Resources/old-marker") == "old-tailbar",
                  "previous user-owned app is preserved in backup-update-* path")
            let installedHelperData = try Data(contentsOf: URL(fileURLWithPath: fixture.helperDirectoryPath + "/TailbarHelper"))
            let stagedHelperData = try Data(contentsOf: URL(fileURLWithPath: fixture.extractedApp + "/Contents/Library/HelperTools/TailbarHelper"))
            check(installedHelperData == stagedHelperData &&
                  readText(fixture.helperPlistPath) == "new-plist",
                  "user-owned existing app update installs new helper files and plist")
            check(logs.lines.contains { $0.contains("update: installed v0.10.6 to \(fixture.app)") },
                  "user-owned existing app update logs successful install")

            let interrupted = AppUpdateStatus(phase: .installing, targetVersion: "0.10.6",
                                              message: "Installing Tailbar v0.10.6…",
                                              error: nil, updatedAt: 500)
            try writeStatus(interrupted, to: fixture.statusPath)
            let recoveryLogs = HelperUpdateLogCapture()
            let recoveryUpdater = makeUpdater(fixture, environment: rootEnv, logs: recoveryLogs)
            let live = recoveryUpdater.handleRequest(
                XrayHelperRequest(action: .updateStatus, id: "existing-app-rollback")
            )?.updateStatus
            check(readText(fixture.app + "/Contents/Info.plist")?.contains("<string>0.10.4</string>") == true &&
                  readText(fixture.app + "/Contents/Resources/old-marker") == "old-tailbar" &&
                  !fm.fileExists(atPath: backupPath),
                  "rollback restores previous user-owned app from backup via rename")
            check(readText(fixture.helperDirectoryPath + "/TailbarHelper") == "old-helper" &&
                  readText(fixture.helperPlistPath) == "old-plist",
                  "rollback restores previous helper files and plist")
            check(live?.phase == .failed &&
                  live?.error == "Update was interrupted before completion; previous files were restored" &&
                  !fm.fileExists(atPath: fixture.journalPath),
                  "rollback clears journal and records restored interrupted update status")
            check(recoveryLogs.lines.contains("update: recovery rolled back interrupted update"),
                  "rollback logs restored interrupted update")
        } catch {
            check(false, "existing-app temp install/rollback failed: \(error.localizedDescription)")
        }
    } catch {
        check(false, "existing-app temp install fixture failed: \(error.localizedDescription)")
    }

    do {
        let fixture = try makeFixture("symlink-existing", symlinkExistingApp: true)
        let simulated = SimulatedRootEnvironment(existingAppPath: fixture.app)
        let logs = HelperUpdateLogCapture()
        let updater = makeUpdater(fixture, environment: simulated.environment(), logs: logs)
        let workDir = fixture.updateDirectory + "/work-symlink"
        try fm.createDirectory(atPath: workDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var errorMessage = ""
        do {
            _ = try updater.installUpdate(extractedApp: fixture.extractedApp,
                                          plan: fixture.plan,
                                          workDir: workDir,
                                          targetVersion: "0.10.6")
            check(false, "symlink existing Tailbar.app must be rejected by installUpdate")
        } catch {
            errorMessage = error.localizedDescription
        }
        check(errorMessage.contains("Existing Tailbar.app at \(fixture.app) is missing, not a directory, or a symbolic link"),
              "symlink existing Tailbar.app is rejected with clear non-directory/symlink error")
        let applicationsNames = (try? fm.contentsOfDirectory(atPath: fixture.applications).sorted()) ?? []
        let symlinkDestination = try? fm.destinationOfSymbolicLink(atPath: fixture.app)
        check(applicationsNames == ["Tailbar.app"] &&
              symlinkDestination == fixture.appTarget,
              "symlink rejection leaves existing app symlink and Applications untouched without backup")
        check(readText(fixture.app + "/Contents/Info.plist")?.contains("<string>0.10.4</string>") == true &&
              readText(fixture.helperDirectoryPath + "/TailbarHelper") == "old-helper" &&
              readText(fixture.helperPlistPath) == "old-plist" &&
              !fm.fileExists(atPath: fixture.journalPath),
              "symlink rejection leaves target app, helper files and journal untouched")
    } catch {
        check(false, "existing-app symlink rejection temp test failed: \(error.localizedDescription)")
    }
}

private func runHelperStartupStaleFailedStatusTempIntegrationTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }

    let fm = FileManager.default
    let base = fm.temporaryDirectory
        .appendingPathComponent("tailbar-helper-startup-status-\(UUID().uuidString)", isDirectory: true)
    do {
        try fm.createDirectory(at: base, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
    } catch {
        check(false, "helper startup temp fixture could not create temp directory: \(error.localizedDescription)")
        return
    }
    defer { try? fm.removeItem(at: base) }

    struct Fixture {
        let appBundlePath: String
        let helperDirectoryPath: String
        let helperPlistPath: String
        let statusPath: String
        let journalPath: String
        let updateDirectory: String
    }

    func makeFixture(_ name: String, installedVersion: String) throws -> Fixture {
        let root = base.appendingPathComponent(name, isDirectory: true).path
        let app = root + "/Applications/Tailbar.app"
        let contents = app + "/Contents"
        try fm.createDirectory(atPath: contents, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755])
        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>\(installedVersion)</string></dict></plist>
        """
        try Data(infoPlist.utf8).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
        let updateDirectory = root + "/Library/Application Support/Tailbar/update"
        try fm.createDirectory(atPath: updateDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        return Fixture(
            appBundlePath: app,
            helperDirectoryPath: root + "/Library/PrivilegedHelperTools/app.tailbar.helper",
            helperPlistPath: root + "/Library/LaunchDaemons/app.tailbar.helperd.plist",
            statusPath: updateDirectory + "/status.json",
            journalPath: updateDirectory + "/journal.json",
            updateDirectory: updateDirectory
        )
    }

    func makeUpdater(_ fixture: Fixture, logs: HelperUpdateLogCapture) -> HelperUpdater {
        HelperUpdater(
            appBundlePath: fixture.appBundlePath,
            helperDirectoryPath: fixture.helperDirectoryPath,
            helperPlistPath: fixture.helperPlistPath,
            statusPath: fixture.statusPath,
            log: { logs.lines.append($0) },
            onRestartRequested: { _ in },
            reloadLaunchdPlist: { _, _ in },
            recoveryEnvironment: HelperStaleAppRecoveryEnvironment(
                startupDelay: 0,
                terminationGrace: 0,
                killGrace: 0,
                listProcesses: { [] },
                isProcessAlive: { _ in false },
                sendSignal: { _, _ in },
                consoleUserUID: { nil },
                launchApp: { _, _ in false },
                sleep: { _ in }
            )
        )
    }

    func writeStatus(_ status: AppUpdateStatus, to path: String) throws {
        let data = try JSONEncoder().encode(status)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    func readStatus(_ path: String) -> AppUpdateStatus? {
        guard let data = fm.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(AppUpdateStatus.self, from: data)
    }

    func liveStatus(_ updater: HelperUpdater) -> AppUpdateStatus? {
        updater.handleRequest(XrayHelperRequest(action: .updateStatus, id: "selftest-update-status"))?.updateStatus
    }

    do {
        let fixture = try makeFixture("stale-failed", installedVersion: "0.10.4")
        let staleError = "Downloaded Tailbar.app at /Library/Application Support/Tailbar/update/work-old/extracted/Tailbar.app is not owned by root"
        let stale = AppUpdateStatus(phase: .failed, targetVersion: "0.10.3",
                                    message: "Update failed", error: staleError, updatedAt: 100)
        try writeStatus(stale, to: fixture.statusPath)
        let logs = HelperUpdateLogCapture()
        let updater = makeUpdater(fixture, logs: logs)
        let live = liveStatus(updater)
        let persisted = readStatus(fixture.statusPath)
        check(live?.phase == .idle && live?.targetVersion == nil &&
              live?.message == nil && live?.error == nil &&
              (live?.updatedAt ?? 0) > 100,
              "helper startup temp test clears stale failed 0.10.3 status when 0.10.4 is installed")
        check(persisted == live && persisted?.phase == .idle,
              "helper startup temp test persists cleared stale failed status to status.json")
        check(logs.lines.contains("update: cleared stale failed status for v0.10.3 (installed v0.10.4)"),
              "helper startup temp test logs stale failed status cleanup")
    } catch {
        check(false, "helper startup stale failed temp test failed: \(error.localizedDescription)")
    }

    do {
        let fixture = try makeFixture("newer-failed", installedVersion: "0.10.4")
        let error = "Downloaded Tailbar.app at /tmp/extracted/Tailbar.app is not owned by root"
        let failed = AppUpdateStatus(phase: .failed, targetVersion: "0.10.5",
                                     message: "Update failed", error: error, updatedAt: 200)
        try writeStatus(failed, to: fixture.statusPath)
        let logs = HelperUpdateLogCapture()
        let updater = makeUpdater(fixture, logs: logs)
        let live = liveStatus(updater)
        let persisted = readStatus(fixture.statusPath)
        check(live?.phase == .failed && live?.targetVersion == "0.10.5" &&
              live?.message == "Update failed" && live?.error == error &&
              live?.updatedAt == 200,
              "helper startup temp test keeps failed status for newer target 0.10.5 on installed 0.10.4")
        check(persisted == live &&
              !logs.lines.contains(where: { $0.contains("cleared stale failed status") }),
              "helper startup temp test does not clear or persist changes for newer failed target")
    } catch {
        check(false, "helper startup newer failed temp test failed: \(error.localizedDescription)")
    }

    do {
        let fixture = try makeFixture("failed-with-journal", installedVersion: "0.10.4")
        let error = "Update was interrupted and rollback is incomplete: helper file restore failed"
        let failed = AppUpdateStatus(phase: .failed, targetVersion: "0.10.3",
                                     message: "Update failed", error: error, updatedAt: 300)
        try writeStatus(failed, to: fixture.statusPath)
        let workDir = fixture.updateDirectory + "/work-abcdef"
        let backup = workDir + "/helper-backup/0-TailbarHelper"
        try fm.createDirectory(atPath: (backup as NSString).deletingLastPathComponent,
                               withIntermediateDirectories: true)
        try Data("helper-backup".utf8).write(to: URL(fileURLWithPath: backup))
        let journal = UpdateTransactionJournal(
            schemaVersion: 1, targetVersion: "0.10.3", workDir: workDir,
            backupAppPath: nil, appExistedBefore: false, helperBackups: [],
            plistPath: fixture.helperPlistPath, plistChanged: false,
            phase: .failed, startedAt: 1
        )
        try JSONEncoder().encode(journal).write(to: URL(fileURLWithPath: fixture.journalPath))
        let logs = HelperUpdateLogCapture()
        let updater = makeUpdater(fixture, logs: logs)
        let live = liveStatus(updater)
        let persisted = readStatus(fixture.statusPath)
        check(live == failed && persisted == failed &&
              fm.fileExists(atPath: fixture.journalPath) &&
              fm.fileExists(atPath: backup),
              "helper startup temp test keeps stale failed status, journal and backups when journal exists")
        check(logs.lines.contains(where: { $0.contains("recovery journal retained for manual recovery") }) &&
              !logs.lines.contains(where: { $0.contains("cleared stale failed status") }),
              "helper startup temp test logs retained journal and skips stale cleanup")
    } catch {
        check(false, "helper startup journal temp test failed: \(error.localizedDescription)")
    }

    do {
        let fixture = try makeFixture("interrupted-installing", installedVersion: "0.10.4")
        let installing = AppUpdateStatus(phase: .installing, targetVersion: "0.10.3",
                                         message: "Installing Tailbar v0.10.3…", error: nil, updatedAt: 400)
        try writeStatus(installing, to: fixture.statusPath)
        let logs = HelperUpdateLogCapture()
        let updater = makeUpdater(fixture, logs: logs)
        let live = liveStatus(updater)
        let persisted = readStatus(fixture.statusPath)
        check(live?.phase == .failed &&
              live?.error == "Update was interrupted before completion" &&
              live?.targetVersion == "0.10.3" && persisted == live,
              "helper startup temp test still runs interrupted installing recovery instead of stale cleanup")
        check(!logs.lines.contains(where: { $0.contains("cleared stale failed status") }),
              "helper startup temp test does not replace interrupted install recovery with idle")
    } catch {
        check(false, "helper startup interrupted install temp test failed: \(error.localizedDescription)")
    }
}

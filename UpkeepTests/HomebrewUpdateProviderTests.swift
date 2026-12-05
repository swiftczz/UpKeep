import XCTest

@testable import Upkeep

final class HomebrewUpdateProviderTests: XCTestCase {
    func testOutdatedAutoUpdatesCaskIsUpdateAvailable() {
        let status = HomebrewUpdateProvider.resolvedStatus(
            currentVersion: "1.34493.0",
            remoteVersion: "1.34493.1,255293a41a25d54c5177aa9614fb4cd620e70b78"
        )
        XCTAssertEqual(status, .updateAvailable)
    }

    func testCurrentAutoUpdatesCaskIsUpToDate() {
        let status = HomebrewUpdateProvider.resolvedStatus(
            currentVersion: "1.34493.1",
            remoteVersion: "1.34493.1,255293a41a25d54c5177aa9614fb4cd620e70b78"
        )
        XCTAssertEqual(status, .upToDate)
    }

    func testMashedCaskVersionWithMatchingBuildIsNotAnUpdate() {
        let status = HomebrewUpdateProvider.resolvedStatus(
            currentVersion: "5.80.7",
            remoteVersion: "5.80.7.66659",
            buildVersion: "66659"
        )
        XCTAssertEqual(status, .upToDate)
    }

    func testCaskVersionMatchingBundleVersionIsUpToDate() {
        let status = HomebrewUpdateProvider.resolvedStatus(
            currentVersion: "1.38",
            remoteVersion: "1.38.1",
            buildVersion: "1.38.1"
        )
        XCTAssertEqual(status, .upToDate)
    }

    func testUnversionedLatestCaskStaysSelfManaged() {
        let status = HomebrewUpdateProvider.resolvedStatus(
            currentVersion: "1.0",
            remoteVersion: "latest"
        )
        XCTAssertEqual(status, .selfManaged)
    }

    func testPrefersCaskHomepageOverExistingUpdaterURL() {
        let existing = URL(
            string: "https://antigravity-hub-auto-updater.example/manifest"
        )
        XCTAssertEqual(
            HomebrewUpdateProvider.homepageURL(
                caskHomepage: "https://antigravity.google/product/antigravity-2",
                existing: existing
            )?.absoluteString,
            "https://antigravity.google/product/antigravity-2"
        )
    }

    func testKeepsExistingHomepageWhenCaskOmitsHomepage() {
        let existing = URL(string: "https://example.com")
        XCTAssertEqual(
            HomebrewUpdateProvider.homepageURL(caskHomepage: nil, existing: existing),
            existing
        )
        XCTAssertEqual(
            HomebrewUpdateProvider.homepageURL(caskHomepage: "  ", existing: existing),
            existing
        )
    }

    func testPrefersHomebrewWhenBrewHasUpdate() {
        XCTAssertTrue(claim(.electronBuilder, .updateAvailable, feed: true, brew: true))
        XCTAssertTrue(claim(.vscodeUpdater, .updateAvailable, feed: true, brew: true))
        XCTAssertTrue(claim(.sparkle, .updateAvailable, feed: true, brew: true))
        XCTAssertTrue(claim(.tauri, .upToDate, feed: true, brew: true))
        XCTAssertTrue(claim(.customAPI, .checking, feed: true, brew: true))
        XCTAssertTrue(claim(.githubReleases, .upToDate, feed: true, brew: true))
    }

    func testClaimsInstalledCaskWhenBrewHasNoUpdate() {
        XCTAssertTrue(claim(.electronBuilder, .checking, feed: true, brew: false))
        XCTAssertFalse(claim(.electronBuilder, .updateAvailable, feed: true, brew: false))
        XCTAssertTrue(claim(.vscodeUpdater, .checking, feed: true, brew: false))
        XCTAssertFalse(claim(.vscodeUpdater, .updateAvailable, feed: true, brew: false))
        XCTAssertTrue(claim(.sparkle, .upToDate, feed: true, brew: false))
        XCTAssertTrue(claim(.tauri, .checking, feed: true, brew: false))
        XCTAssertFalse(claim(.customAPI, .updateAvailable, feed: true, brew: false))
        XCTAssertTrue(claim(.githubReleases, .checking, feed: true, brew: false))
    }

    func testClaimsCaskAndRetainsSparkleFeedForChecks() throws {
        let info = try JSONDecoder().decode(
            BrewInfoResponse.self,
            from: Data(
                """
                {
                  "casks": [
                    {
                      "token": "screendrop",
                      "version": "0.31.3",
                      "homepage": "https://example.com/screendrop",
                      "url": null,
                      "artifacts": [
                        {
                          "app": ["Screendrop.app"],
                          "target": "/Applications/Screendrop.app"
                        }
                      ]
                    }
                  ]
                }
                """.utf8
            )
        )
        let outdated = try JSONDecoder().decode(
            BrewOutdatedResponse.self,
            from: Data(#"{"casks":[]}"#.utf8)
        )
        let snapshot = HomebrewSnapshot(
            info: info,
            outdated: outdated,
            packageApplicationPaths: [:]
        )
        let application = AppRecord(
            name: "Screendrop",
            bundleIdentifier: "com.fayazahmed.Screendrop",
            applicationURL: URL(fileURLWithPath: "/Applications/Screendrop.app"),
            currentVersion: "0.31.3",
            updateConfiguration: UpdateConfiguration(
                mechanism: .sparkle, feedURL: URL(string: "https://example.com/appcast.xml")),
            status: .upToDate,
            lastInstalledAt: .now
        )

        let enriched = snapshot.applying(to: application)

        XCTAssertEqual(enriched.updateConfiguration.mechanism, .homebrew)
        XCTAssertEqual(enriched.updateConfiguration.identifier, "screendrop")
        XCTAssertEqual(enriched.alternateUpdateConfiguration?.mechanism, .sparkle)
        XCTAssertEqual(
            enriched.alternateUpdateConfiguration?.feedURL,
            URL(string: "https://example.com/appcast.xml")
        )
        XCTAssertEqual(enriched.homebrewCaskToken, "screendrop")
        XCTAssertEqual(enriched.channelTitle, "Homebrew")
        XCTAssertNil(enriched.installedUpdateConfiguration?.mechanism)

        for mechanism in UpdateMechanism.allCases where mechanism.canBeAlternateUpdateMechanism {
            var installed = application
            installed.installedUpdateConfiguration = UpdateConfiguration(mechanism: mechanism)
            let checked = snapshot.applying(to: installed)
            XCTAssertEqual(checked.updateConfiguration.mechanism, .homebrew)
            // An update Upkeep installed keeps showing its own route.
            XCTAssertEqual(checked.installedUpdateConfiguration?.mechanism, mechanism)
            XCTAssertEqual(
                checked.channelTitle, installed.installedUpdateConfiguration?.channel.title)
        }
    }

    func testCaskBrewAlreadyInstalledIsUpToDateWhateverTheAppReports() throws {
        // DBX's 0.6.64 cask installs an app built as 0.6.64-beta.20261102.1.
        func check(
            appVersion: String, brewInstalled: String, brewWouldUpgrade: Bool = false
        ) throws -> AppRecord {
            let info = try JSONDecoder().decode(
                BrewInfoResponse.self,
                from: Data(
                    """
                    {"casks":[{"token":"dbx","version":"0.6.64","installed":"\(brewInstalled)",
                      "auto_updates":true,"homepage":"https://dbxio.com/",
                      "url":"https://github.com/t8y2/dbx/releases/download/v0.6.64/DBX_0.6.64_arm64.dmg",
                      "artifacts":[{"app":["DBX.app"],"target":"/Applications/DBX.app"}]}]}
                    """.utf8))
            // `brew outdated --greedy-auto-updates` lists the cask only when brew finds the
            // app's bundle older than the cask.
            let listed =
                #"{"name":"dbx","installed_versions":["\#(brewInstalled)"],"current_version":"0.6.64"}"#
            let outdated = try JSONDecoder().decode(
                BrewOutdatedResponse.self,
                from: Data(#"{"casks":[\#(brewWouldUpgrade ? listed : "")]}"#.utf8))
            return HomebrewSnapshot(info: info, outdated: outdated, packageApplicationPaths: [:])
                .applying(
                    to: AppRecord(
                        name: "DBX",
                        bundleIdentifier: "com.dbx.app",
                        applicationURL: URL(fileURLWithPath: "/Applications/DBX.app"),
                        currentVersion: appVersion,
                        updateConfiguration: UpdateConfiguration(
                            mechanism: .homebrew, identifier: "dbx"),
                        status: .upToDate))
        }

        let current = try check(appVersion: "0.6.64-beta.20261102.1", brewInstalled: "0.6.64")
        XCTAssertEqual(current.updateConfiguration.mechanism, .homebrew)
        XCTAssertEqual(current.status, .upToDate)
        XCTAssertEqual(current.latestVersion, "0.6.64-beta.20261102.1")
        XCTAssertFalse(current.canAutomaticallyUpdate)

        // The app updated itself, leaving brew's record stale, to the release build that
        // still reports its beta version. brew finds no newer app version and won't upgrade.
        let promoted = try check(appVersion: "0.6.64-beta.20261102.1", brewInstalled: "0.6.62")
        XCTAssertEqual(promoted.status, .upToDate)
        XCTAssertEqual(promoted.latestVersion, "0.6.64-beta.20261102.1")
        XCTAssertFalse(promoted.canAutomaticallyUpdate)
        XCTAssertEqual(try check(appVersion: "0.6.64", brewInstalled: "0.6.62").status, .upToDate)

        let older = try check(
            appVersion: "0.6.63-beta.20261030.1", brewInstalled: "0.6.62", brewWouldUpgrade: true)
        XCTAssertEqual(older.status, .updateAvailable)
        XCTAssertEqual(older.latestVersion, "0.6.64")
        XCTAssertTrue(older.canAutomaticallyUpdate)
    }

    func testAnAppThatUpdatesItselfKeepsItsOwnUpdateWhenBrewHasTheSameOne() throws {
        let info = try JSONDecoder().decode(
            BrewInfoResponse.self,
            from: Data(
                """
                {"casks":[{"token":"screendrop","version":"0.32.0","installed":"0.31.3",
                  "auto_updates":true,"homepage":"https://example.com/screendrop","url":null,
                  "artifacts":[{"app":["Screendrop.app"],"target":"/Applications/Screendrop.app"}]}]}
                """.utf8))
        let outdated = try JSONDecoder().decode(
            BrewOutdatedResponse.self,
            from: Data(
                #"{"casks":[{"name":"screendrop","installed_versions":["0.31.3"],"current_version":"0.32.0"}]}"#
                    .utf8))
        let application = AppRecord(
            name: "Screendrop",
            bundleIdentifier: "com.fayazahmed.Screendrop",
            applicationURL: URL(fileURLWithPath: "/Applications/Screendrop.app"),
            currentVersion: "0.31.3",
            updateConfiguration: UpdateConfiguration(
                mechanism: .sparkle, feedURL: URL(string: "https://example.com/appcast.xml")),
            status: .updateAvailable,
            latestVersion: "0.32.0"
        )

        let enriched = HomebrewSnapshot(
            info: info, outdated: outdated, packageApplicationPaths: [:]
        ).applying(to: application)

        XCTAssertEqual(enriched.updateConfiguration.mechanism, .sparkle)
        XCTAssertEqual(enriched.latestVersion, "0.32.0")
    }

    func testReadsWhyBrewDeclinedAnUpgrade() {
        let output = """
            ==> Auto-updating Homebrew...
            Warning: Not upgrading dbx, no newer app version was detected
            """
        XCTAssertEqual(
            HomebrewUpdateProvider.skippedUpgradeReason(in: output, token: "dbx"),
            "no newer app version was detected")
        XCTAssertNil(HomebrewUpdateProvider.skippedUpgradeReason(in: output, token: "db"))
        XCTAssertNil(
            HomebrewUpdateProvider.skippedUpgradeReason(
                in: "==> Upgrading 1 outdated package:\ndbx 0.6.76 -> 0.6.77", token: "dbx"))
        XCTAssertEqual(
            HomebrewUpgradeError.skipped(reason: "no newer app version was detected")
                .localizedDescription,
            "Homebrew 没有升级：已安装的应用不比它提供的版本旧。")
    }

    func testKeepsFirstPartyUpdateAvailableWhenBrewHasNoUpdate() throws {
        let info = try JSONDecoder().decode(
            BrewInfoResponse.self,
            from: Data(
                """
                {
                  "casks": [
                    {
                      "token": "screendrop",
                      "version": "0.31.3",
                      "homepage": "https://example.com/screendrop",
                      "url": null,
                      "artifacts": [
                        {
                          "app": ["Screendrop.app"],
                          "target": "/Applications/Screendrop.app"
                        }
                      ]
                    }
                  ]
                }
                """.utf8
            )
        )
        let outdated = try JSONDecoder().decode(
            BrewOutdatedResponse.self,
            from: Data(#"{"casks":[]}"#.utf8)
        )
        let snapshot = HomebrewSnapshot(
            info: info,
            outdated: outdated,
            packageApplicationPaths: [:]
        )
        let application = AppRecord(
            name: "Screendrop",
            bundleIdentifier: "com.fayazahmed.Screendrop",
            applicationURL: URL(fileURLWithPath: "/Applications/Screendrop.app"),
            currentVersion: "0.31.3",
            updateConfiguration: UpdateConfiguration(
                mechanism: .sparkle, feedURL: URL(string: "https://example.com/appcast.xml")),
            status: .updateAvailable,
            latestVersion: "0.32.0"
        )

        let enriched = snapshot.applying(to: application)

        XCTAssertEqual(enriched.updateConfiguration.mechanism, .sparkle)
        XCTAssertEqual(enriched.latestVersion, "0.32.0")
        XCTAssertEqual(enriched.homebrewCaskToken, "screendrop")
    }

    func testMergesReleaseNotesFromAlternateSourceIntoHomebrewRecord() {
        var homebrew = AppRecord(
            name: "Termio",
            bundleIdentifier: "sh.termio.app",
            applicationURL: URL(fileURLWithPath: "/Applications/termio.app"),
            currentVersion: "0.48.0",
            updateConfiguration: UpdateConfiguration(mechanism: .homebrew, identifier: "termio"),
            status: .upToDate,
            latestVersion: "0.48.0",
            homebrewCaskToken: "termio"
        )
        homebrew.alternateUpdateConfiguration = UpdateConfiguration(mechanism: .sparkle)
        homebrew.alternateUpdateConfiguration?.feedURL = URL(
            string: "https://downloads.termio.sh/appcast.xml")

        var checked = homebrew.alternateUpdateCheckRecord!
        checked.status = .upToDate
        checked.latestVersion = "0.48.0"
        checked.releaseNotes = "Termio release notes"
        checked.releaseNotesURL = URL(string: "https://example.com/releases/0.48.0")

        let merged = HomebrewUpdateProvider.mergeAlternateCheckResult(
            checked, intoHomebrew: homebrew)

        XCTAssertEqual(merged.updateConfiguration.mechanism, .homebrew)
        XCTAssertEqual(merged.releaseNotes, "Termio release notes")
        XCTAssertEqual(merged.releaseNotesURL, URL(string: "https://example.com/releases/0.48.0"))
        XCTAssertEqual(merged.alternateUpdateConfiguration?.mechanism, .sparkle)
    }

    func testAlternateUpdateWinsWhenBrewIsCurrent() {
        let homebrew = AppRecord(
            name: "Termio",
            bundleIdentifier: "sh.termio.app",
            applicationURL: URL(fileURLWithPath: "/Applications/termio.app"),
            currentVersion: "0.48.0",
            updateConfiguration: UpdateConfiguration(mechanism: .homebrew, identifier: "termio"),
            status: .upToDate,
            latestVersion: "0.48.0",
            homebrewCaskToken: "termio",
            installedUpdateConfiguration: UpdateConfiguration(mechanism: .homebrew)
        )
        var checked = AppRecord(
            name: "Termio",
            bundleIdentifier: "sh.termio.app",
            applicationURL: URL(fileURLWithPath: "/Applications/termio.app"),
            currentVersion: "0.48.0",
            updateConfiguration: UpdateConfiguration(
                mechanism: .sparkle, feedURL: URL(string: "https://downloads.termio.sh/appcast.xml")
            ),
            status: .updateAvailable,
            latestVersion: "0.49.0",
            canAutomaticallyUpdate: true
        )
        checked.releaseNotes = "New first-party release"

        let merged = HomebrewUpdateProvider.mergeAlternateCheckResult(
            checked, intoHomebrew: homebrew)

        XCTAssertEqual(merged.updateConfiguration.mechanism, .sparkle)
        XCTAssertEqual(merged.latestVersion, "0.49.0")
        XCTAssertEqual(merged.homebrewCaskToken, "termio")
        XCTAssertEqual(merged.releaseNotes, "New first-party release")
        XCTAssertEqual(merged.installedUpdateConfiguration?.mechanism, .homebrew)
        XCTAssertEqual(merged.channelTitle, "Website")
        XCTAssertEqual(merged.channelSystemImage, UpdateChannel.website.systemImage)
    }

    func testNewerReleaseWinsWhenBothSourcesHaveAnUpdate() {
        func merged(brew: String, alternate: String) -> AppRecord {
            let homebrew = AppRecord(
                name: "Termio",
                bundleIdentifier: "sh.termio.app",
                applicationURL: URL(fileURLWithPath: "/Applications/termio.app"),
                currentVersion: "0.48.0",
                updateConfiguration: UpdateConfiguration(mechanism: .homebrew, identifier: "termio"),
                status: .updateAvailable,
                latestVersion: brew,
                homebrewCaskToken: "termio"
            )
            let checked = AppRecord(
                name: "Termio",
                bundleIdentifier: "sh.termio.app",
                applicationURL: URL(fileURLWithPath: "/Applications/termio.app"),
                currentVersion: "0.48.0",
                updateConfiguration: UpdateConfiguration(
                    mechanism: .sparkle,
                    feedURL: URL(string: "https://downloads.termio.sh/appcast.xml")),
                status: .updateAvailable,
                latestVersion: alternate,
                canAutomaticallyUpdate: true
            )
            return HomebrewUpdateProvider.mergeAlternateCheckResult(
                checked, intoHomebrew: homebrew)
        }

        let newer = merged(brew: "0.49.0", alternate: "0.50.0")
        XCTAssertEqual(newer.updateConfiguration.mechanism, .sparkle)
        XCTAssertEqual(newer.latestVersion, "0.50.0")
        XCTAssertEqual(newer.homebrewCaskToken, "termio")

        let same = merged(brew: "0.49.0,123", alternate: "0.49.0")
        XCTAssertEqual(same.updateConfiguration.mechanism, .homebrew)
        XCTAssertEqual(same.latestVersion, "0.49.0,123")

        let older = merged(brew: "0.50.0", alternate: "0.49.0")
        XCTAssertEqual(older.updateConfiguration.mechanism, .homebrew)
        XCTAssertEqual(older.latestVersion, "0.50.0")
    }

    func testHomebrewDoesNotTakeOverANewerFirstPartyRelease() {
        XCTAssertFalse(
            HomebrewUpdateProvider.shouldClaimInstalledCask(
                mechanism: .githubReleases, status: .updateAvailable, hasCheckableFeed: true,
                brewHasUpdate: true, alternateHasNewerRelease: true))
        XCTAssertTrue(
            HomebrewUpdateProvider.shouldClaimInstalledCask(
                mechanism: .githubReleases, status: .updateAvailable, hasCheckableFeed: true,
                brewHasUpdate: true, alternateHasNewerRelease: false))

        XCTAssertTrue(HomebrewUpdateProvider.isNewerRelease("2.1", than: "2.0,456"))
        XCTAssertFalse(HomebrewUpdateProvider.isNewerRelease("2.0", than: "2.0,456"))
        XCTAssertFalse(HomebrewUpdateProvider.isNewerRelease(nil, than: "2.0"))
    }

    func testFallsBackToHomebrewWhenFirstPartyCheckFails() {
        XCTAssertTrue(claim(.vscodeUpdater, .selfManaged, feed: true, brew: false))
        XCTAssertTrue(claim(.electronBuilder, .unavailable("更新源暂时无法访问。"), feed: true, brew: false))
        XCTAssertTrue(claim(.sparkle, .unavailable("更新源暂时无法访问。"), feed: true, brew: false))
        XCTAssertTrue(claim(.tauri, .selfManaged, feed: true, brew: false))
    }

    func testClaimsCasksWithNoFirstPartyProtocol() {
        XCTAssertTrue(claim(.sparkle, .selfManaged, feed: false, brew: false))
        XCTAssertTrue(claim(.selfManaged, .selfManaged, feed: false, brew: false))
        XCTAssertTrue(claim(.homebrew, .selfManaged, feed: false, brew: false))
    }

    func testExtractsApplicationPathsFromPackageReceiptFileList() {
        let paths = HomebrewUpdateProvider.applicationPaths(
            inPackageFileList: """
                Applications
                Applications/SF Symbols Beta.app
                Applications/SF Symbols Beta.app/Contents/MacOS/SF Symbols Beta
                Library/Application Support/Example/config.json
                """
        )

        XCTAssertEqual(paths, ["/Applications/SF Symbols Beta.app"])
    }

    func testExtractsMultipleApplicationsFromPackageReceiptFileList() {
        let paths = HomebrewUpdateProvider.applicationPaths(
            inPackageFileList: """
                Applications/First.app/Contents/Info.plist
                /Applications/Second.app/Contents/Info.plist
                Applications/First.app/Contents/MacOS/First
                """
        )

        XCTAssertEqual(paths, ["/Applications/First.app", "/Applications/Second.app"])
    }

    private func claim(
        _ mechanism: UpdateMechanism,
        _ status: UpdateStatus,
        feed: Bool,
        brew: Bool
    ) -> Bool {
        HomebrewUpdateProvider.shouldClaimInstalledCask(
            mechanism: mechanism,
            status: status,
            hasCheckableFeed: feed,
            brewHasUpdate: brew
        )
    }

    func testParsesCurlProgressBarPercent() {
        let parser = HomebrewOutputProgressParser()
        let progress = parser.consuming(
            "####                                                                     12.5%\r")
        XCTAssertEqual(progress.status, "正在下载…")
        XCTAssertEqual(progress.fractionCompleted ?? 0, 0.125, accuracy: 0.0001)
    }

    func testParsesPercentSplitAcrossChunks() {
        let parser = HomebrewOutputProgressParser()
        _ = parser.consuming("==> Downloading https://example.com\n##### 4")
        let progress = parser.consuming("2.0%\r")
        XCTAssertEqual(progress.fractionCompleted ?? 0, 0.42, accuracy: 0.0001)
    }

    func testParsesHomebrewDownloadSizeRatio() {
        let parser = HomebrewOutputProgressParser()
        let progress = parser.consuming(
            "\u{001B}[34m⠋\u{001B}[0m cask ###### Downloading  25.0MB/ 50.0MB"
        )
        XCTAssertEqual(progress.status, "正在下载…")
        XCTAssertEqual(progress.fractionCompleted ?? 0, 0.5, accuracy: 0.0001)
    }

    func testCompletedDownloadSwitchesToInstalling() {
        let parser = HomebrewOutputProgressParser()
        let downloading = parser.consuming(
            "######################################################################## 100.0%\r")
        XCTAssertEqual(downloading.fractionCompleted ?? 0, 1, accuracy: 0.0001)
        XCTAssertEqual(downloading.stage, .downloading)

        let installing = parser.consuming("\n==> Installing Cask token\n")
        XCTAssertEqual(installing.status, "正在安装…")
        XCTAssertEqual(installing.stage, .installing)
        XCTAssertNil(installing.fractionCompleted)
    }

    func testDownloadFileIsNamedByTheURLHashLikeHomebrew() {
        // Matches the file Homebrew 7 wrote for this cask's download.
        let file = HomebrewDownloadFile(
            downloadURL: "https://github.com/ollama/ollama/releases/download/v0.40.8/Ollama-darwin.zip",
            cacheDirectory: URL(fileURLWithPath: "/tmp/cache"))
        XCTAssertEqual(
            file.namePrefix, "95ae0fac0063c7cd315d02c7822450d4c6e4467adb18e00b877eb128684c1bfc--")
        XCTAssertEqual(file.directory.path, "/tmp/cache/downloads")
    }

    func testReadsOnlyThisDownloadsPartialFile() throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(
            "HomebrewDownloadFile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let downloads = cache.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let file = HomebrewDownloadFile(downloadURL: "https://example.com/App.zip", cacheDirectory: cache)
        XCTAssertNil(file.partialBytes())

        try Data(count: 10).write(to: downloads.appendingPathComponent("\(file.namePrefix)App.zip"))
        try Data(count: 20).write(to: downloads.appendingPathComponent("0000--App.zip.incomplete"))
        XCTAssertNil(file.partialBytes())

        try Data(count: 4_096).write(
            to: downloads.appendingPathComponent("\(file.namePrefix)App.zip.incomplete"))
        XCTAssertEqual(file.partialBytes(), 4_096)
    }

    func testFileSizeDrivesDownloadProgressUntilBrewMovesOn() {
        let tracker = HomebrewUpgradeProgress()
        // Bytes before the size is known: downloading, but not yet measurable.
        let early = tracker.observe(fileBytes: 50)
        XCTAssertEqual(early.stage, .downloading)
        XCTAssertNil(early.fractionCompleted)
        XCTAssertEqual(early.completedBytes, 50)

        tracker.setTotalBytes(200)
        _ = tracker.consuming("==> Downloading https://example.com/App.zip\n")
        let measured = tracker.observe(fileBytes: 100)
        XCTAssertEqual(measured.fractionCompleted ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(measured.totalBytes, 200)

        let installing = tracker.consuming("==> Installing Cask app\n")
        XCTAssertEqual(installing.stage, .installing)
        XCTAssertNil(installing.completedBytes)
    }
}

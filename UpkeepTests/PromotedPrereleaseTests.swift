import Foundation
import XCTest

@testable import Upkeep

/// DBX promotes a verified beta to stable without rebuilding it: the stable feed
/// says 0.6.63 while its package is the 0.6.63-beta.20261101.3 build.
final class PromotedPrereleaseTests: XCTestCase {
    private let feed = URL(string: "https://dl.dbxio.com/releases/latest/latest.json")!

    func testInstalledBetaPromotedToStableIsUpToDate() async {
        let app = await check(
            installed: "0.6.63-beta.20261101.3",
            package: "v0.6.63-beta.20261101.3/DBX_0.6.63-beta.20261101.3_arm64.app.tar.gz")

        XCTAssertEqual(app.status, .upToDate)
        XCTAssertEqual(app.latestVersion, "0.6.63-beta.20261101.3")
        XCTAssertFalse(app.canAutomaticallyUpdate)
        // A later check that fails must not bring the update back.
        var failed = app
        failed.status = .unavailable("Tauri Updater 更新源暂时无法访问。")
        XCTAssertFalse(failed.needsUpdate)
    }

    func testOlderBetaStillUpdatesToThePromotedBuild() async {
        let app = await check(
            installed: "0.6.63-beta.20261031.1",
            package: "v0.6.63-beta.20261101.3/DBX_0.6.63-beta.20261101.3_arm64.app.tar.gz")

        XCTAssertEqual(app.status, .updateAvailable)
        XCTAssertEqual(app.latestVersion, "0.6.63")
        XCTAssertTrue(app.canAutomaticallyUpdate)
    }

    func testBetaStillUpdatesToAStableBuildOfItsOwn() async {
        let app = await check(
            installed: "0.6.63-beta.20261101.3", package: "v0.6.63/DBX_0.6.63_arm64.app.tar.gz")

        XCTAssertEqual(app.status, .updateAvailable)
        XCTAssertEqual(app.latestVersion, "0.6.63")
    }

    private func check(installed: String, package: String) async -> AppRecord {
        let feed = feed
        let provider = TauriUpdateProvider(fetchData: { url in
            XCTAssertEqual(url, feed)
            return Data(
                """
                {"version":"0.6.63","notes":"修复一些已知问题。","platforms":{
                  "darwin-aarch64":{"url":"https://dl.dbxio.com/releases/stable/\(package)?v=1"},
                  "darwin-x86_64":{"url":"https://dl.dbxio.com/releases/stable/\(package)?v=1"}
                }}
                """.utf8)
        })
        return await provider.check(
            AppRecord(
                name: "DBX",
                bundleIdentifier: "com.dbx.app",
                applicationURL: URL(fileURLWithPath: "/Applications/DBX.app"),
                currentVersion: installed,
                updateConfiguration: UpdateConfiguration(mechanism: .tauri, feedURL: feed)))
    }
}

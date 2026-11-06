import XCTest

@testable import Upkeep

final class VersionComparatorTests: XCTestCase {
    func testCommitBasedCaskVersionsCompareBuildNumbersInsteadOfHashPrefixes() {
        let old = "17761,e2e53f861482e080bf45054ba49ef471f9849937"
        let current = "17764,5252b193cfd52b4bcd868135e21e4563f2f326ec"
        XCTAssertFalse(VersionComparator.isNewer(old, than: "5252b193c", build: "17764"))
        XCTAssertFalse(VersionComparator.isNewer(current, than: "5252b193c", build: "17764"))
        XCTAssertTrue(VersionComparator.isNewer(current, than: "e2e53f861", build: "17761"))
    }

    func testNumericVersionComparison() {
        XCTAssertTrue(VersionComparator.isNewer("2.10", than: "2.9"))
        XCTAssertFalse(VersionComparator.isNewer("2.9", than: "2.10"))
        XCTAssertFalse(VersionComparator.isNewer("3.1.0", than: "3.1.0"))
    }

    func testStableSuffixDoesNotCreateFalseUpdate() {
        XCTAssertFalse(
            VersionComparator.isNewer("2.19.0.2258 release", than: "2.19.0.2258")
        )
    }

    func testReleaseIsNewerThanPrereleaseWithSameComponents() {
        XCTAssertTrue(VersionComparator.isNewer("4.0", than: "4.0 beta"))
        XCTAssertTrue(VersionComparator.isNewer("4.0 rc1", than: "4.0 beta 2"))
    }

    func testDetectsPrereleaseVersions() {
        XCTAssertTrue(VersionComparator.isPrerelease("4.2.2-beta.2"))
        XCTAssertTrue(VersionComparator.isPrerelease("1.0 alpha"))
        XCTAssertTrue(VersionComparator.isPrerelease("2.0-rc.1"))
        XCTAssertFalse(VersionComparator.isPrerelease("4.2.1"))
        XCTAssertFalse(VersionComparator.isPrerelease("2.19.0.2258 release"))
    }

    func testHomebrewCaskVersionMatchingInstalledBuildIsNotNewer() {
        XCTAssertFalse(
            VersionComparator.isNewer("5.80.7.66659", than: "5.80.7", build: "66659")
        )
        XCTAssertTrue(VersionComparator.isNewer("5.80.7.66659", than: "5.80.7"))
        XCTAssertTrue(
            VersionComparator.isNewer("5.80.8.66660", than: "5.80.7", build: "66659")
        )
    }

    func testCaskVersionEqualToBundleVersionIsNotNewerThanShortVersion() {
        XCTAssertFalse(
            VersionComparator.isNewer("1.38.1", than: "1.38", build: "1.38.1")
        )
        XCTAssertTrue(
            VersionComparator.isNewer("1.38.2", than: "1.38", build: "1.38.1")
        )
    }

    func testComparesPrereleaseNumbersWithinTheSameLabel() {
        // DeepSeek Harness ships nightly release candidates with build = version.
        XCTAssertTrue(
            VersionComparator.isNewer("0.2.1-rc.3", than: "0.2.1-rc.2", build: "0.2.1-rc.2"))
        XCTAssertFalse(
            VersionComparator.isNewer("0.2.1-rc.2", than: "0.2.1-rc.3", build: "0.2.1-rc.3"))
        XCTAssertFalse(
            VersionComparator.isNewer("0.2.1-rc.2", than: "0.2.1-rc.2", build: "0.2.1-rc.2"))
        XCTAssertTrue(VersionComparator.isNewer("2.0-beta.10", than: "2.0-beta.9"))
        XCTAssertTrue(VersionComparator.isNewer("2.0rc2", than: "2.0rc1"))
        XCTAssertTrue(VersionComparator.isNewer("2.0-preview.2", than: "2.0-preview.1"))
        XCTAssertTrue(VersionComparator.isNewer("2.0-rc.1", than: "2.0-beta.9"))
        XCTAssertTrue(VersionComparator.isNewer("2.0", than: "2.0-rc.9"))
        XCTAssertFalse(VersionComparator.isNewer("2.0-rc.9", than: "2.0"))
    }

    func testPromotedPrereleaseNeedsAPackageNamingTheWholeInstalledVersion() {
        let installed = "0.6.63-beta.20261101.3"
        func package(_ path: String) -> URL { URL(string: "https://dl.dbxio.com/releases/\(path)")! }
        let promoted = package(
            "stable/v0.6.63-beta.20261101.3/DBX_0.6.63-beta.20261101.3_arm64.app.tar.gz")

        XCTAssertTrue(
            VersionComparator.isPromotedPrerelease(installed, as: "0.6.63", packageURL: promoted))
        XCTAssertTrue(
            VersionComparator.isPromotedPrerelease(installed, as: "v0.6.63.0", packageURL: promoted))

        // Another build of the same beta, or a package that names no version.
        for other in [
            "stable/v0.6.63-beta.20261101.30/DBX_arm64.app.tar.gz",
            "stable/v0.6.63-beta.20261101.3.1/DBX_arm64.app.tar.gz",
            "stable/v10.6.63-beta.20261101.3/DBX_arm64.app.tar.gz",
            "stable/DBX_arm64.app.tar.gz",
        ] {
            XCTAssertFalse(
                VersionComparator.isPromotedPrerelease(
                    installed, as: "0.6.63", packageURL: package(other)), other)
        }
        // A newer release, a later pre-release, or an installed release build.
        XCTAssertFalse(
            VersionComparator.isPromotedPrerelease(installed, as: "0.6.64", packageURL: promoted))
        XCTAssertFalse(
            VersionComparator.isPromotedPrerelease(
                installed, as: "0.6.63-beta.20261102.1", packageURL: promoted))
        XCTAssertFalse(
            VersionComparator.isPromotedPrerelease("0.6.63", as: "0.6.63", packageURL: promoted))
        XCTAssertFalse(
            VersionComparator.isPromotedPrerelease(installed, as: "0.6.63", packageURL: nil))
    }
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Upkeep

final class ApplicationIconClientTests: XCTestCase {
    func testLoadsAnIconAtTheDisplayScaleAndCachesIt() async throws {
        let url = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Calculator.app is not available")
        }
        let client = ApplicationIconClient.live()
        XCTAssertNil(client.cached(url, 2))

        let loaded = await client.load(url, "1", 2)
        let icon = try XCTUnwrap(loaded)
        XCTAssertEqual(icon.width, 256)
        XCTAssertEqual(icon.height, 256)
        XCTAssertTrue(client.cached(url, 2)?.image === icon)
        XCTAssertEqual(client.cached(url, 2)?.revision, "1")

        let standard = await client.load(url, "1", 1)
        XCTAssertEqual(standard?.width, 128)
    }

    func testReadsTheIconAgainWhenAnUpdateReplacesTheBundle() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Probe.app", isDirectory: true)
        try makeBundle(at: url, red: 1, blue: 0)
        let client = ApplicationIconClient.live()

        let firstLoad = await client.load(url, "1.0", 1)
        let first = try XCTUnwrap(firstLoad)

        // Updaters swap a new bundle into the same path.
        try FileManager.default.removeItem(at: url)
        try makeBundle(at: url, red: 0, blue: 1)
        let sameRevision = await client.load(url, "1.0", 1)
        XCTAssertTrue(sameRevision === first)

        let secondLoad = await client.load(url, "2.0", 1)
        let second = try XCTUnwrap(secondLoad)
        XCTAssertNotEqual(pixels(of: second), pixels(of: first))
        XCTAssertTrue(client.cached(url, 1)?.image === second)
        XCTAssertEqual(client.cached(url, 1)?.revision, "2.0")
    }

    func testAnUpdatedBundleIsNotShownAsAnAppThatCannotOpen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Probe.app", isDirectory: true)
        // Mid-install the bundle names an executable that is not there yet.
        try makeBundle(at: url, red: 1, blue: 0, executable: "Probe")
        let client = ApplicationIconClient.live()
        let blockedLoad = await client.load(url, "partial", 1)
        let blocked = try XCTUnwrap(blockedLoad)

        let executables = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"),
            to: executables.appendingPathComponent("Probe"))
        // Launch Services would keep the blocked icon for a few seconds after this.
        let installedLoad = await client.load(url, "installed", 1)
        let installed = try XCTUnwrap(installedLoad)
        XCTAssertNotEqual(pixels(of: installed), pixels(of: blocked))
    }

    private func makeBundle(
        at url: URL, red: CGFloat, blue: CGFloat, executable: String? = nil
    ) throws {
        let resources = url.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = NSMutableDictionary(dictionary: [
            "CFBundleIdentifier": "test.upkeep.icon-probe",
            "CFBundlePackageType": "APPL",
            "CFBundleIconFile": "AppIcon",
        ])
        info["CFBundleExecutable"] = executable
        try info.write(to: url.appendingPathComponent("Contents/Info.plist"))

        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(
                resources.appendingPathComponent("AppIcon.icns") as CFURL,
                UTType.icns.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func pixels(of image: CGImage) -> Data? {
        image.dataProvider?.data as Data?
    }
}

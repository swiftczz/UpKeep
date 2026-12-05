import Foundation
import Network
import XCTest

@testable import Upkeep

final class PackageDownloadTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAnInterruptedDownloadContinuesInsideTheUpdateFolder() async throws {
        let payload = Self.payload(byteCount: 2_500_000)
        let server = try PackageServer(payload: payload, dropsFirstResponseAfter: 1_500_000)
        let statuses = StatusLog()

        let downloaded = try await ApplicationPackageInstaller.download(
            from: server.url(path: "App.zip"), into: directory,
            progress: { statuses.append($0.status) })

        XCTAssertEqual(downloaded, directory.appendingPathComponent("App.zip"))
        XCTAssertEqual(try Data(contentsOf: downloaded), payload)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path), ["App.zip"])
        let requests = server.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests.first?["range"])
        XCTAssertEqual(requests.last?["range"], "bytes=1500000-")
        XCTAssertEqual(requests.last?["if-range"], PackageServer.etag)
        XCTAssertTrue(statuses.values.contains("连接中断，正在继续下载…"))
    }

    func testAServerThatIgnoresTheRangeStartsTheFileOver() async throws {
        let payload = Self.payload(byteCount: 2_500_000)
        let server = try PackageServer(
            payload: payload, dropsFirstResponseAfter: 1_500_000, honorsRanges: false)

        let downloaded = try await ApplicationPackageInstaller.download(
            from: server.url(path: "App.zip"), into: directory, progress: { _ in })

        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(try Data(contentsOf: downloaded), payload)
    }

    func testAbandonedUpdateFoldersAreRemovedAndARunningOneIsKept() throws {
        let fileManager = FileManager.default
        let running = try UpdateWorkingDirectory(in: directory)
        defer { running.remove() }

        // Left by an update that quit: its lock file remains, nobody holds it.
        let abandoned = directory.appendingPathComponent("Upkeep-update-abandoned")
        try fileManager.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try Data().write(to: abandoned.appendingPathComponent(".lock"))
        try Data("partial".utf8).write(to: abandoned.appendingPathComponent("download.partial"))

        // Older versions kept no lock.
        let hourAgo = Date.now.addingTimeInterval(-UpdateWorkingDirectory.unlockedAge - 60)
        let oldUnlocked = directory.appendingPathComponent("Upkeep-update-old")
        let newUnlocked = directory.appendingPathComponent("Upkeep-update-new")
        for folder in [oldUnlocked, newUnlocked] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let oldStaged = directory.appendingPathComponent("Upkeep-download-old")
        try Data("staged".utf8).write(to: oldStaged)
        for item in [oldUnlocked, oldStaged] {
            try fileManager.setAttributes([.modificationDate: hourAgo], ofItemAtPath: item.path)
        }
        let unrelated = directory.appendingPathComponent("CFNetworkDownload_other.tmp")
        try Data("other".utf8).write(to: unrelated)

        UpdateWorkingDirectory.removeAbandoned(in: directory)

        XCTAssertTrue(fileManager.fileExists(atPath: running.url.path))
        XCTAssertFalse(fileManager.fileExists(atPath: abandoned.path))
        XCTAssertFalse(fileManager.fileExists(atPath: oldUnlocked.path))
        XCTAssertFalse(fileManager.fileExists(atPath: oldStaged.path))
        XCTAssertTrue(fileManager.fileExists(atPath: newUnlocked.path))
        XCTAssertTrue(fileManager.fileExists(atPath: unrelated.path))

        running.remove()
        XCTAssertFalse(fileManager.fileExists(atPath: running.url.path))
    }

    func testAnAbandonedFolderWithAMountedDiskImageIsRemoved() throws {
        let image = directory.appendingPathComponent("Probe.dmg")
        let abandoned = directory.appendingPathComponent("Upkeep-update-mounted")
        let mountPoint = abandoned.appendingPathComponent("extracted/volume")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try Data().write(to: abandoned.appendingPathComponent(".lock"))
        do {
            try ProcessRunner.blockingRun(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: [
                    "create", "-size", "1m", "-fs", "HFS+", "-volname", "Probe", "-quiet",
                    image.path,
                ])
            try ProcessRunner.blockingRun(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: [
                    "attach", image.path, "-nobrowse", "-readonly", "-noverify", "-mountpoint",
                    mountPoint.path,
                ])
        } catch {
            throw XCTSkip("hdiutil is not available: \(error)")
        }
        defer {
            _ = try? ProcessRunner.blockingRun(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["detach", mountPoint.path, "-quiet", "-force"])
        }

        UpdateWorkingDirectory.removeAbandoned(in: directory)

        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    }

    private static func payload(byteCount: Int) -> Data {
        Data((0..<byteCount).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
    }
}

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [String] = []

    func append(_ status: String) {
        lock.lock()
        statuses.append(status)
        lock.unlock()
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return statuses
    }
}

/// Serves one file over loopback HTTP, with an ETag and byte ranges, and can cut its first
/// response short the way a failing CDN node does.
private final class PackageServer: @unchecked Sendable {
    static let etag = "\"v1\""

    private let payload: Data
    private let dropsFirstResponseAfter: Int?
    private let honorsRanges: Bool
    private let listener: NWListener
    private let queue = DispatchQueue(label: "PackageServer")
    private let lock = NSLock()
    private var receivedRequests: [[String: String]] = []

    init(payload: Data, dropsFirstResponseAfter: Int?, honorsRanges: Bool = true) throws {
        self.payload = payload
        self.dropsFirstResponseAfter = dropsFirstResponseAfter
        self.honorsRanges = honorsRanges
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard listener.port != nil else {
            throw XCTSkip("Could not listen on loopback")
        }
    }

    deinit {
        listener.cancel()
    }

    func url(path: String) -> URL {
        URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/\(path)")!
    }

    /// Each request's headers, with lowercased names.
    var requests: [[String: String]] {
        lock.lock()
        defer { lock.unlock() }
        return receivedRequests
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHead(on: connection, buffer: Data())
    }

    private func receiveHead(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                respond(
                    to: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receiveHead(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        var headers: [String: String] = [:]
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        lock.lock()
        let isFirst = receivedRequests.isEmpty
        receivedRequests.append(headers)
        lock.unlock()

        var start = 0
        var status = "200 OK"
        var rangeHeader = ""
        if honorsRanges, headers["if-range"] == Self.etag,
            let range = headers["range"]?.wholeMatch(of: /bytes=(\d+)-/),
            let offset = Int(range.1), offset < payload.count
        {
            start = offset
            status = "206 Partial Content"
            rangeHeader = "Content-Range: bytes \(offset)-\(payload.count - 1)/\(payload.count)\r\n"
        }
        var body = payload[start...]
        let head =
            "HTTP/1.1 \(status)\r\nContent-Type: application/zip\r\n"
            + "Content-Length: \(body.count)\r\nETag: \(Self.etag)\r\nAccept-Ranges: bytes\r\n"
            + rangeHeader + "Connection: close\r\n\r\n"
        if isFirst, let dropsFirstResponseAfter {
            body = body.prefix(dropsFirstResponseAfter)
        }
        // Close with a FIN after the last byte, so the client reads everything sent.
        connection.send(
            content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { [queue] _ in
                queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
            })
    }
}

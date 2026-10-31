import XCTest

@testable import Upkeep

final class ProcessRunnerTests: XCTestCase {
    func testBlockingRunDrainsLargeOutput() throws {
        let output = try ProcessRunner.blockingRun(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: [
                "-c",
                "(yes o | head -c 200000) & (yes e | head -c 200000 >&2) & wait",
            ]
        )

        XCTAssertEqual(output.data.count, 200_000)
        XCTAssertEqual(output.errorData.count, 200_000)
    }

    func testCaptureTTYMakesStdoutATerminal() async throws {
        let output = try await ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-c", #"if [[ -t 1 ]]; then printf '42.0%%'; else printf 'notty'; fi"#],
            captureTTY: true
        )
        XCTAssertTrue(
            output.standardOutput.contains("42.0%"),
            "expected TTY progress output, got: \(output.standardOutput)"
        )
    }

    func testPipesDoNotLookLikeATerminal() async throws {
        let output = try await ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-c", #"if [[ -t 1 ]]; then printf '42.0%%'; else printf 'notty'; fi"#]
        )
        XCTAssertTrue(output.standardOutput.contains("notty"))
    }

    func testQuitStopsMarkedCommandsWithWhatTheyStartedAndNothingElse() async throws {
        let printed = PrintedProcessIDs()
        let bash = URL(fileURLWithPath: "/bin/bash")
        // The background sleep stands in for the download Homebrew's auto-update starts.
        async let marked = ProcessRunner.run(
            executableURL: bash, arguments: ["-c", "sleep 60 & echo started $!; wait"],
            stopsWhenUpkeepQuits: true, onOutput: { printed.record($0) })
        async let unmarked = ProcessRunner.run(
            executableURL: bash, arguments: ["-c", "echo unmarked $$; exec sleep 60"],
            onOutput: { printed.record($0) })

        let started = try await printed.processID(after: "started")
        let other = try await printed.processID(after: "unmarked")
        defer { kill(other, SIGKILL) }

        ProcessRunner.stopCommandsForQuit()

        do {
            _ = try await marked
            XCTFail("The marked command should have been stopped")
        } catch ProcessRunnerError.failed(let status, _) {
            XCTAssertEqual(status, SIGTERM)
        }
        let deadline = Date.now.addingTimeInterval(5)
        while kill(started, 0) == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(kill(started, 0), -1, "What the command started should stop with it")
        XCTAssertEqual(kill(other, 0), 0, "A command that wasn't marked should keep running")

        kill(other, SIGKILL)
        _ = try? await unmarked
    }
}

/// Process IDs that test commands print as "<label> <pid>".
private final class PrintedProcessIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func record(_ chunk: String) {
        lock.lock()
        text += chunk
        lock.unlock()
    }

    func processID(after label: String) async throws -> pid_t {
        let deadline = Date.now.addingTimeInterval(5)
        while Date.now < deadline {
            let words = lock.withLock { text.split(whereSeparator: \.isWhitespace) }
            if let index = words.firstIndex(of: Substring(label)), index + 1 < words.count,
                let id = pid_t(words[index + 1])
            {
                return id
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NeverPrinted(label: label)
    }

    struct NeverPrinted: Error {
        let label: String
    }
}

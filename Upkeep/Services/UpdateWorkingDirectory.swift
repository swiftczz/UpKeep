import Darwin
import Foundation

/// The temporary folder one update downloads and unpacks in. The update holds a lock in it
/// while it runs, so a later launch can tell which folders an update that never finished
/// left behind, such as when Upkeep quit in the middle of a download.
final class UpdateWorkingDirectory {
    static let namePrefix = "Upkeep-update-"
    /// Older versions staged each finished download here before moving it into the folder.
    static let legacyDownloadPrefix = "Upkeep-download-"
    /// Older versions held no lock, so only their folders this old count as abandoned.
    static let unlockedAge: TimeInterval = 60 * 60
    private static let lockName = ".lock"

    let url: URL
    private let lockDescriptor: Int32

    init(in temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws {
        url = temporaryDirectory.appendingPathComponent(
            Self.namePrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let lockPath = url.appendingPathComponent(Self.lockName).path
        lockDescriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if lockDescriptor >= 0 {
            flock(lockDescriptor, LOCK_EX | LOCK_NB)
        }
    }

    func remove() {
        Self.removeItem(at: url)
        if lockDescriptor >= 0 {
            close(lockDescriptor)
        }
    }

    /// Removes what updates that never finished left in the temporary folder.
    static func removeAbandoned(
        in temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        now: Date = .now
    ) {
        let children =
            (try? FileManager.default.contentsOfDirectory(
                at: temporaryDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey]
            )) ?? []
        for child in children {
            let name = child.lastPathComponent
            guard name.hasPrefix(namePrefix) || name.hasPrefix(legacyDownloadPrefix) else {
                continue
            }
            let descriptor = open(
                child.appendingPathComponent(lockName).path, O_RDWR | O_CLOEXEC)
            if descriptor >= 0 {
                // A running update holds the lock; the system drops it when Upkeep quits.
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                    removeItem(at: child)
                }
                close(descriptor)
            } else {
                let modified =
                    (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? now
                if now.timeIntervalSince(modified) >= unlockedAge {
                    removeItem(at: child)
                }
            }
        }
    }

    /// An update that quit while a disk image was open leaves it mounted in the folder,
    /// and a mounted image can't be deleted.
    private static func removeItem(at url: URL) {
        // Mount points are real paths, /private/var rather than /var; resolvingSymlinksInPath
        // would strip the /private.
        let root = (realPath(of: url) ?? url.path) + "/"
        for mountPoint in mountPoints() where mountPoint.hasPrefix(root) {
            _ = try? ProcessRunner.blockingRun(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["detach", mountPoint, "-quiet", "-force"]
            )
        }
        try? FileManager.default.removeItem(at: url)
    }

    private static func realPath(of url: URL) -> String? {
        guard let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    private static func mountPoints() -> [String] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&mounts, MNT_NOWAIT))
        guard let mounts, count > 0 else { return [] }
        return (0..<count).map { index in
            withUnsafeBytes(of: mounts[index].f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
    }
}

import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Synchronization

struct ApplicationIconClient: Sendable {
    /// Answers synchronously so a view can render an already loaded icon in its first frame.
    /// It is the last icon read for the bundle, which may predate the bundle's latest revision.
    var cached: @Sendable (_ applicationURL: URL, _ displayScale: CGFloat) -> CachedApplicationIcon?
    var load:
        @Sendable (_ applicationURL: URL, _ revision: String, _ displayScale: CGFloat) async ->
            CGImage?

    static func live() -> ApplicationIconClient {
        let cache = ApplicationIconCache()
        return ApplicationIconClient(
            cached: { applicationURL, displayScale in
                cache.cachedIcon(for: applicationURL, displayScale: displayScale)
            },
            load: { applicationURL, revision, displayScale in
                await cache.icon(
                    for: applicationURL, revision: revision, displayScale: displayScale)
            }
        )
    }
}

/// An icon with the bundle revision it was read at. Updates replace a bundle at the same
/// path, so the path alone cannot tell an outdated icon from a current one.
struct CachedApplicationIcon: Sendable {
    let revision: String
    let image: CGImage
}

private actor ApplicationIconCache {
    private struct CacheKey: Hashable {
        let path: String
        let displayScale: Int

        init(_ applicationURL: URL, displayScale: CGFloat) {
            path = applicationURL.standardizedFileURL.path
            self.displayScale = Int((displayScale * 100).rounded())
        }
    }

    private struct PendingKey: Hashable {
        let key: CacheKey
        let revision: String
    }

    /// One icon per bundle and scale; reading a newer revision replaces it.
    private let cachedIcons = Mutex<[CacheKey: CachedApplicationIcon]>([:])
    private var pendingIcons: [PendingKey: Task<CGImage?, Never>] = [:]

    nonisolated func cachedIcon(
        for applicationURL: URL, displayScale: CGFloat
    ) -> CachedApplicationIcon? {
        let key = CacheKey(applicationURL, displayScale: displayScale)
        return cachedIcons.withLock { $0[key] }
    }

    func icon(for applicationURL: URL, revision: String, displayScale: CGFloat) async -> CGImage? {
        let key = CacheKey(applicationURL, displayScale: displayScale)

        let cachedIcon = cachedIcons.withLock { $0[key] }
        if let cachedIcon, cachedIcon.revision == revision {
            return cachedIcon.image
        }
        let pendingKey = PendingKey(key: key, revision: revision)
        if let pendingIcon = pendingIcons[pendingKey] {
            return await pendingIcon.value
        }

        // Icons are visible content the user is waiting for; at a lower priority they
        // wait behind the scan's disk reads and Homebrew's processes.
        let wasReplaced = cachedIcon != nil
        let task = Task.detached(priority: .userInitiated) {
            if wasReplaced || Self.changedRecently(applicationURL) {
                Self.refreshRegistration(of: applicationURL)
            }
            return Self.generateIcon(for: applicationURL, displayScale: displayScale)
        }
        pendingIcons[pendingKey] = task

        let icon = await task.value
        pendingIcons[pendingKey] = nil
        if let icon {
            cachedIcons.withLock {
                $0[key] = CachedApplicationIcon(revision: revision, image: icon)
            }
        }
        return icon
    }

    /// Launch Services learns about a replaced bundle a few seconds late, and until then
    /// draws it as an app that cannot open. Registering the bundle first reads its real icon.
    static func refreshRegistration(of applicationURL: URL) {
        guard applicationURL.pathExtension == "app" else { return }
        LSRegisterURL(applicationURL as CFURL, true)
    }

    /// Registering takes tens of milliseconds, so only bundles that just changed pay for it.
    static func changedRecently(_ applicationURL: URL, now: Date = .now) -> Bool {
        let values = try? applicationURL.resourceValues(forKeys: [.attributeModificationDateKey])
        guard let changedAt = values?.attributeModificationDate else { return false }
        return now.timeIntervalSince(changedAt) < 10 * 60
    }

    /// Reads the bundle's icon through Launch Services. Quick Look thumbnails were
    /// used before, but its agent can stall and leave icons missing indefinitely.
    static func generateIcon(for applicationURL: URL, displayScale: CGFloat) -> CGImage? {
        let image = NSWorkspace.shared.icon(forFile: applicationURL.path)
        var rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        // The rect is in points; the transform picks the representation for this scale.
        let scale = NSAffineTransform()
        scale.scale(by: max(displayScale, 1))
        return image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: scale])
    }
}

private struct ApplicationIconClientKey: EnvironmentKey {
    static let defaultValue = ApplicationIconClient.live()
}

extension EnvironmentValues {
    var applicationIconClient: ApplicationIconClient {
        get { self[ApplicationIconClientKey.self] }
        set { self[ApplicationIconClientKey.self] = newValue }
    }
}

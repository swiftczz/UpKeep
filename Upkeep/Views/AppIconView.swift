import CoreGraphics
import SwiftUI

struct AppIconView: View {
    let applicationURL: URL
    /// Changes when the bundle is replaced, so an updated app's new icon is read.
    var revision = ""
    let size: CGFloat
    @Environment(\.applicationIconClient) private var applicationIconClient
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedIcon: LoadedIcon?

    private struct LoadedIcon {
        let applicationURL: URL
        let icon: CachedApplicationIcon
    }

    private struct IconRequest: Equatable {
        let applicationURL: URL
        let revision: String
    }

    var body: some View {
        Group {
            if let icon {
                Image(decorative: icon, scale: displayScale)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.18)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .task(id: IconRequest(applicationURL: applicationURL, revision: revision)) {
            guard applicationIconClient.cached(applicationURL, displayScale)?.revision != revision
            else { return }
            let image = await applicationIconClient.load(applicationURL, revision, displayScale)
            guard !Task.isCancelled, let image else { return }
            // Only icons that were actually missing fade in; an updated icon swaps in place.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                loadedIcon = LoadedIcon(
                    applicationURL: applicationURL,
                    icon: CachedApplicationIcon(revision: revision, image: image))
            }
        }
        .accessibilityHidden(true)
    }

    /// Cached icons render in the first frame, so reused rows never flash the placeholder.
    /// After an update the previous icon stays until the new one has been read.
    private var icon: CGImage? {
        let candidates = [
            applicationIconClient.cached(applicationURL, displayScale),
            loadedIcon.flatMap { $0.applicationURL == applicationURL ? $0.icon : nil },
        ].compactMap { $0 }
        return (candidates.first { $0.revision == revision } ?? candidates.first)?.image
    }
}

extension AppIconView {
    init(application: AppRecord, size: CGFloat) {
        self.init(
            applicationURL: application.applicationURL,
            revision: application.iconRevision,
            size: size)
    }
}

extension AppRecord {
    /// Any reinstall moves the bundle's modification date; the versions cover bundles
    /// whose date could not be read.
    var iconRevision: String {
        let modified = applicationModificationDate.map { "\($0.timeIntervalSinceReferenceDate)" }
        return [currentVersion, buildVersion ?? "", modified ?? ""].joined(separator: "|")
    }
}

import Foundation

enum VersionComparator {
    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        isNewer(candidate, than: installed, build: nil)
    }

    static func isNewer(_ candidate: String, than installed: String, build: String?) -> Bool {
        if let build = build?.nonBlankValue {
            // Development casks can use `build,commit` while the app exposes a
            // shortened commit as its version. Hash prefixes have no version order.
            if candidate.range(of: #"^[0-9]+,[0-9a-fA-F]{7,64}$"#, options: .regularExpression)
                != nil,
                installed.range(of: #"^[0-9a-fA-F]{7,64}$"#, options: .regularExpression) != nil,
                build.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil,
                let candidateBuild = candidate.split(separator: ",").first
            {
                return isNewer(String(candidateBuild), than: build)
            }

            if matchesInstalledBuild(candidate, build: build) {
                return false
            }

            if candidate == "\(installed).\(build)"
                || candidate == "\(installed),\(build)"
                || candidate == "\(installed)_\(build)"
            {
                return false
            }
        }

        if let candidateValue = ParsedVersion(candidate),
            let installedValue = ParsedVersion(installed)
        {
            return candidateValue > installedValue
        }

        return candidate.compare(
            installed,
            options: [.numeric, .caseInsensitive],
            range: nil,
            locale: Locale(identifier: "en_US_POSIX")
        ) == .orderedDescending
    }

    static func isPrerelease(_ rawValue: String) -> Bool {
        guard let parsed = ParsedVersion(rawValue) else { return false }
        return parsed.prereleaseRank < 3
    }

    /// Whether a release is the installed pre-release promoted unchanged, as when
    /// DBX's stable feed names 0.6.63 but points at the package of the installed
    /// 0.6.63-beta.20261101.3. Installing it leaves the pre-release version behind.
    static func isPromotedPrerelease(
        _ installed: String, as release: String, packageURL: URL?
    ) -> Bool {
        guard let packageURL,
            let installedValue = ParsedVersion(installed),
            let releaseValue = ParsedVersion(release),
            installedValue.prereleaseRank < 3, releaseValue.prereleaseRank == 3,
            installedValue.hasSameNumbers(as: releaseValue)
        else {
            return false
        }

        // The package must name the whole installed version, not a longer one like beta.10.
        let address = packageURL.absoluteString.removingPercentEncoding ?? packageURL.absoluteString
        let version = NSRegularExpression.escapedPattern(
            for: installed.trimmingCharacters(in: .whitespacesAndNewlines))
        return address.range(
            of: #"(?<![0-9.])"# + version + #"(?![0-9]|\.[0-9])"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// Homebrew often publishes `CFBundleVersion` (e.g. ImHex 1.38.1) while the
    /// app's marketing string is shorter (1.38). That is the same installed copy.
    private static func matchesInstalledBuild(_ candidate: String, build: String) -> Bool {
        if candidate == build {
            return true
        }

        guard let candidateValue = ParsedVersion(candidate),
            let buildValue = ParsedVersion(build)
        else {
            return false
        }

        return !(candidateValue > buildValue) && !(buildValue > candidateValue)
    }
}

private struct ParsedVersion: Comparable {
    let components: [Int]
    let prereleaseRank: Int
    /// The number after a pre-release label, so `rc.3` sorts after `rc.2`.
    let prereleaseNumber: Int

    init?(_ rawValue: String) {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let expression = try? NSRegularExpression(
                pattern: #"(?i)^v?(\d+(?:[._-]\d+)*)"#
            ),
            let match = expression.firstMatch(
                in: value,
                range: NSRange(value.startIndex..., in: value)
            ),
            let versionRange = Range(match.range(at: 1), in: value)
        else {
            return nil
        }

        components = value[versionRange]
            .split(whereSeparator: { $0 == "." || $0 == "_" || $0 == "-" })
            .compactMap { Int($0) }

        guard !components.isEmpty else { return nil }

        let suffix = value[versionRange.upperBound...].lowercased()
        if suffix.contains("alpha") {
            prereleaseRank = 0
        } else if suffix.contains("beta") {
            prereleaseRank = 1
        } else if suffix.contains("rc") || suffix.contains("pre") {
            prereleaseRank = 2
        } else {
            prereleaseRank = 3
        }
        prereleaseNumber =
            prereleaseRank < 3
            ? suffix.firstMatch(of: /(?:alpha|beta|rc|pre)[a-z]*[._ -]?(\d+)/).flatMap {
                Int($0.1)
            } ?? 0
            : 0
    }

    /// Whether the numbers match, whatever the pre-release labels.
    func hasSameNumbers(as other: ParsedVersion) -> Bool {
        let length = max(components.count, other.components.count)
        return (0..<length).allSatisfy { index in
            (index < components.count ? components[index] : 0)
                == (index < other.components.count ? other.components[index] : 0)
        }
    }

    static func < (lhs: ParsedVersion, rhs: ParsedVersion) -> Bool {
        let length = max(lhs.components.count, rhs.components.count)

        for index in 0..<length {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right {
                return left < right
            }
        }

        if lhs.prereleaseRank != rhs.prereleaseRank {
            return lhs.prereleaseRank < rhs.prereleaseRank
        }
        return lhs.prereleaseNumber < rhs.prereleaseNumber
    }
}

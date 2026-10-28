import Foundation

/// How long Upkeep waits after an application's last check before it checks that
/// application again on its own. The default is chosen in Settings, in minutes.
enum AutomaticCheckInterval {
    static let defaultsKey = "automaticCheckIntervalMinutes"
    static let defaultMinutes = 10
    /// At least five minutes, so frequent checks don't use up GitHub's request quota.
    static let range = 5...1440

    static func clamped(_ minutes: Int) -> Int {
        min(max(minutes, range.lowerBound), range.upperBound)
    }

    static func minutes(in userDefaults: UserDefaults) -> Int {
        guard userDefaults.object(forKey: defaultsKey) != nil else { return defaultMinutes }
        return clamped(userDefaults.integer(forKey: defaultsKey))
    }

    /// Short titles such as "30 分钟", "6 小时" and "每天".
    static func title(minutes: Int) -> String {
        if minutes == 1440 { return "每天" }
        if minutes % 60 == 0 { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }
}

/// How often one application is checked automatically, chosen in its details.
enum ApplicationCheckInterval: Hashable, Sendable {
    /// Follows the default interval in Settings.
    case automatic
    case minutes(Int)
    /// Checked only when the user checks for updates.
    case manualOnly

    static let presets: [ApplicationCheckInterval] = [
        .minutes(30), .minutes(60), .minutes(360), .minutes(1440),
    ]

    /// Stored as minutes, where zero means manual only.
    init?(storedMinutes: Int) {
        switch storedMinutes {
        case 0: self = .manualOnly
        case 1...: self = .minutes(AutomaticCheckInterval.clamped(storedMinutes))
        default: return nil
        }
    }

    var storedMinutes: Int? {
        switch self {
        case .automatic: nil
        case .minutes(let minutes): minutes
        case .manualOnly: 0
        }
    }

    /// Minutes between automatic checks; nil when the application is never checked automatically.
    func minutes(default defaultMinutes: Int) -> Int? {
        switch self {
        case .automatic: AutomaticCheckInterval.clamped(defaultMinutes)
        case .minutes(let minutes): AutomaticCheckInterval.clamped(minutes)
        case .manualOnly: nil
        }
    }

    func title(defaultMinutes: Int) -> String {
        switch self {
        case .automatic: "默认（\(AutomaticCheckInterval.title(minutes: defaultMinutes))）"
        case .minutes(let minutes): AutomaticCheckInterval.title(minutes: minutes)
        case .manualOnly: "仅手动检查"
        }
    }
}

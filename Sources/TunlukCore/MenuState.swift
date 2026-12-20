import Foundation

/// What the status-bar menu shows, decided from plain values so it can be unit-tested.
public enum TunlukStatus: Equatable, Sendable {
    case active
    case paused(until: Date)
    case disabled
}

public struct MenuLayoutState: Equatable, Sendable {
    public let showsAccessibilityWarning: Bool
    public let showsAppSection: Bool
    public let showsPause: Bool
    public let showsResume: Bool
}

public enum MenuState {
    /// Paused = switched off with a pause end that is still in the future.
    public static func status(enabled: Bool, pausedUntil: Date?, now: Date) -> TunlukStatus {
        if enabled { return .active }
        if let until = pausedUntil, until > now { return .paused(until: until) }
        return .disabled
    }

    public static func layout(enabled: Bool, pausedUntil: Date?, now: Date,
                              accessibilityGranted: Bool, hasTargetApp: Bool) -> MenuLayoutState {
        let s = status(enabled: enabled, pausedUntil: pausedUntil, now: now)
        let active = s == .active
        return MenuLayoutState(
            showsAccessibilityWarning: !accessibilityGranted,
            showsAppSection: active && accessibilityGranted && hasTargetApp,
            showsPause: active,
            showsResume: !active)
    }

    // MARK: pause durations

    public static func oneHour(from now: Date) -> Date { now.addingTimeInterval(3600) }

    /// Start of the next local day (00:00) strictly after `now`.
    public static func nextMidnight(after now: Date, calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? now.addingTimeInterval(24 * 3600)
    }

    /// True when a pause end exists and has passed: Tunluk must switch back on.
    public static func pauseExpired(pausedUntil: Date?, now: Date) -> Bool {
        guard let until = pausedUntil else { return false }
        return now >= until
    }

    /// Turkish dative suffix ("a"/"e"/"ya"/"ye") for the last spoken word of a clock time:
    /// the minute when it is not zero (14:30 -> "otuz" -> a), otherwise the hour (14:00 -> "on dört" -> e).
    public static func turkishDativeSuffix(hour: Int, minute: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        let m = ((minute % 60) + 60) % 60
        let units: [Int: String] = [1: "e", 2: "ye", 3: "e", 4: "e", 5: "e", 6: "ya", 7: "ye", 8: "e", 9: "a"]
        if m != 0 {
            if m % 10 == 0 { return [10: "a", 20: "ye", 30: "a", 40: "a", 50: "ye"][m] ?? "a" }
            return units[m % 10] ?? "e"
        }
        switch h {
        case 0: return "a"                  // sıfır
        case 10: return "a"                 // on
        case 20: return "ye"                // yirmi
        default: return units[h % 10] ?? "e"   // 1-9, 11-19 (on bir...), 21-23 (yirmi bir...)
        }
    }

    /// "14:30'a kadar" / "gece yarısına kadar" for a pause end, Turkish.
    public static func turkishUntilPhrase(time: String, hour: Int, minute: Int) -> String {
        if hour == 0 && minute == 0 { return "gece yarısına kadar" }
        return "\(time)'\(turkishDativeSuffix(hour: hour, minute: minute)) kadar"
    }
}

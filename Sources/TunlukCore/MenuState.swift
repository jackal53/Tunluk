import Foundation

/// What the status-bar menu shows, decided from plain values so it can be unit-tested.
public enum TunlukStatus: Equatable, Sendable {
    case active
    case paused(until: Date)
    case disabled
}

public struct MenuLayoutState: Equatable, Sendable {
    public let status: TunlukStatus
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
            status: s,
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

    /// Seconds until the pause ends (nil when there is none), never negative.
    public static func secondsUntilResume(pausedUntil: Date?, now: Date) -> TimeInterval? {
        pausedUntil.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// Turkish dative suffix ("a"/"e"/"ya"/"ye") for a spoken clock time such as 14:30 -> "otuz" -> "a".
    /// The last spoken word is the minute (or "sıfır" for :00).
    public static func turkishDativeSuffix(minute: Int) -> String {
        let m = ((minute % 60) + 60) % 60
        if m == 0 { return "a" }            // sıfır
        if m % 10 == 0 {                    // on, yirmi, otuz, kırk, elli
            return [10: "a", 20: "ye", 30: "a", 40: "a", 50: "ye"][m] ?? "a"
        }
        // bir e, iki ye, üç e, dört e, beş e, altı ya, yedi ye, sekiz e, dokuz a
        return [1: "e", 2: "ye", 3: "e", 4: "e", 5: "e", 6: "ya", 7: "ye", 8: "e", 9: "a"][m % 10] ?? "e"
    }
}

import Foundation

/// When to ask whether the recovery sheet is still there: once a year.
public struct SheetReminder: Codable, Equatable, Sendable {
    private static let year: TimeInterval = 365 * 24 * 60 * 60

    /// When the user last had the sheet. Nil from the notification until the user has answered. That way there is
    /// only one notification, also after a restart or a change of the clock.
    public var seen: Date?

    /// Creates a value.
    public init(seen: Date?) { self.seen = seen }

    /// Whether to ask now. Not if the date is in the future, because then the clock is or was wrong.
    public func isDue(now: Date) -> Bool {
        seen.map { now.timeIntervalSince($0) >= Self.year } ?? true
    }
}

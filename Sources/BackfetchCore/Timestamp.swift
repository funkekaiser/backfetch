import Foundation

/// A time as the file system stores it, and as restic writes it. `Date` would round it.
public struct Timestamp: Comparable, Hashable, Sendable {
    /// Seconds since 1970.
    public var seconds: Int
    /// The rest.
    public var nanoseconds: Int

    /// Creates a time.
    public init(seconds: Int, nanoseconds: Int) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    /// Reads a time that restic has written, or returns nil if it is none.
    init?(rfc3339 text: String) {
        // Foundation's own parser wants to know beforehand whether there are fractions of a second. restic writes
        // between none and nine digits.
        let format = /(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?(Z|[+-]\d\d:\d\d)/
        guard let match = text.wholeMatch(of: format),
            let date = try? Date("\(match.1)\(match.3)", strategy: .iso8601),
            let rest = Int((match.2 ?? "").padding(toLength: 9, withPad: "0", startingAt: 0))
        else { return nil }
        self.init(seconds: Int(date.timeIntervalSince1970), nanoseconds: rest)
    }

    /// The full second at or before a date. Dates that are too far away become the last possible.
    init(roundingDown date: Date) {
        seconds = Int(exactly: date.timeIntervalSince1970.rounded(.down)) ?? .max
        nanoseconds = 0
    }

    /// As exact as `Date` allows, which is about 100 nanoseconds.
    var date: Date {
        // Not both in one sum since 1970, which would be rounded twice as much.
        Date(timeIntervalSince1970: Double(seconds))
            .addingTimeInterval(Double(nanoseconds) / 1_000_000_000)
    }

    /// Earlier and later.
    public static func < (one: Timestamp, other: Timestamp) -> Bool {
        (one.seconds, one.nanoseconds) < (other.seconds, other.nanoseconds)
    }

    /// Downloading a file from iCloud shifts its time by about 100 nanoseconds, because iCloud stores it rounded.
    func isAboutTheSame(as other: Timestamp) -> Bool {
        let difference = sinceEpoch - other.sinceEpoch
        return difference >= .microseconds(-1) && difference <= .microseconds(1)
    }

    private var sinceEpoch: Duration { .seconds(seconds) + .nanoseconds(nanoseconds) }
}

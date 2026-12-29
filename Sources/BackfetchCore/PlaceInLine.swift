import Foundation

/// The place of a destination among those that wait for their turn: whoever has gone longest without one comes first.
public struct PlaceInLine: Comparable, Sendable {
    /// The destination.
    public let id: UUID
    /// Start of its last turn, whatever came of it. Otherwise one that always fails, or is always cut off, would push in
    /// front of all others. Nil if there was none.
    private let lastTurn: Date?

    /// - Parameter status: nil if there is none, or if it cannot be read. It then comes first, and its backup writes a
    ///   new one.
    public init(id: UUID, status: Status?, now: Date) {
        self.id = id
        // A date in the future means that the clock was wrong. It must not come last until then.
        lastTurn = status?.lastTurn.flatMap { $0 > now ? nil : $0 }
    }

    /// Two that are equal have a fixed order too, or each could let the other one go first.
    public static func < (one: PlaceInLine, other: PlaceInLine) -> Bool {
        let (date, otherDate) = (one.lastTurn ?? .distantPast, other.lastTurn ?? .distantPast)
        return date == otherDate ? one.id.uuidString < other.id.uuidString : date < otherDate
    }
}

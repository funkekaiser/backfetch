import Foundation
import Testing

@testable import BackfetchCore

struct PlaceInLineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let low = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    private let high = UUID(uuid: (9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    /// The outcomes with how many hours ago they began, oldest first.
    private func place(_ id: UUID, _ attempts: [(Double, Status.Outcome)] = []) -> PlaceInLine {
        var status = Status()
        for (hours, outcome) in attempts {
            let start = now - hours * 3600
            status.record(.init(start: start, end: start + 60, outcome: outcome))
        }
        return PlaceInLine(id: id, status: status, now: now)
    }

    @Test(
        arguments: [
            .complete(vanished: []), .incomplete(missed: []), .failed(reason: "no"),
            .failed(reason: Status.stoppedBackup),
        ] as [Status.Outcome])
    func whoeverHasGoneLongestWithoutATryComesFirst(outcome: Status.Outcome) {
        #expect(place(high, [(3, outcome)]) < place(low, [(2, .complete(vanished: []))]))
        #expect(place(high, [(3, .complete(vanished: []))]) < place(low, [(2, outcome)]))
        // Its last complete backup is the oldest, but it was tried again since then.
        #expect(
            place(high, [(3, .complete(vanished: []))])
                < place(low, [(9, .complete(vanished: [])), (2, outcome)]))
        #expect(place(high) < place(low, [(1000, outcome)]))
    }

    /// Its job looks for the disk every hour, but does not take a turn for that.
    @Test(arguments: [.complete(vanished: []), .failed(reason: "no")] as [Status.Outcome])
    func lookingForTheDiskIsNoTry(outcome: Status.Outcome) {
        #expect(place(high, [(1, .waitingForDisk)]) < place(low, [(9, outcome)]))
        #expect(
            place(high, [(9, outcome), (1, .waitingForDisk)])
                < place(low, [(8, .complete(vanished: []))]))
    }

    /// Because of a power cut, for example.
    @Test func aTurnWithoutAResultCountsToo() {
        var status = Status()
        status.beginTurn(at: now - 3600)
        let cutOff = PlaceInLine(id: low, status: status, now: now)
        #expect(place(high, [(2, .complete(vanished: []))]) < cutOff)
        #expect(cutOff < place(high, [(0.5, .complete(vanished: []))]))
    }

    /// Exactly one of the two, whoever asks.
    @Test func equalOnesHaveAFixedOrder() {
        #expect(place(low) < place(high) && !(place(high) < place(low)))
        let tried = [(2.0, Status.Outcome.complete(vanished: []))]
        #expect(place(low, tried) < place(high, tried) && !(place(high, tried) < place(low, tried)))
        #expect(!(place(low) < place(low)))
    }

    /// Otherwise it would come last until that date.
    @Test func aDateInTheFutureCountsAsNone() {
        let future = place(high, [(-9000, .complete(vanished: []))])
        #expect(future < place(low, [(1000, .complete(vanished: []))]))
        #expect(place(low) < future)
        #expect(
            PlaceInLine(id: high, status: nil, now: now)
                < place(low, [(1000, .complete(vanished: []))]))
    }
}

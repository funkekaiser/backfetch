import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

struct WaitingLineTests {
    private let scratch: Scratch
    private let saved: SavedSettings
    /// In the order of the line if nobody has had a turn.
    private let ids = (0..<3).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }

    init() throws {
        scratch = try Scratch()
        saved = SavedSettings(root: try JSONStore(folder: scratch.url))
        for id in ids { _ = try saved.createStore(of: id) }
    }

    /// Its last turn was so many hours ago.
    private func setLastTurn(_ index: Int, hoursAgo hours: Double) throws {
        var status = Status()
        let start = Date.now - hours * 3600
        status.record(.init(start: start, end: start, outcome: .complete(vanished: [])))
        try saved.store(of: ids[index]).write(status, to: FileName.status)
    }

    /// Runs `body` while the jobs of these destinations are there.
    private func whileWaiting(_ indices: [Int], _ body: () throws -> Void) throws {
        guard let index = indices.first else { return try body() }
        try BackupLock.run(in: saved.store(of: ids[index])) {
            try whileWaiting(Array(indices.dropFirst()), body)
        }
    }

    @Test func onlyThoseThatWaitCanComeFirst() throws {
        try setLastTurn(2, hoursAgo: 1)
        try whileWaiting([2]) { #expect(timesGivingWay(2) == 0) }
        try whileWaiting([1, 2]) { #expect(timesGivingWay(2) == 2) }
        #expect(timesGivingWay(2) == 0)
    }

    /// How many times out of ten it lets another one go first, if none of them takes its turn.
    private func timesGivingWay(_ index: Int) -> Int {
        var line = WaitingLine(saved: saved, id: ids[index], patience: 2)
        return (0..<10).count { _ in line.givesWay(now: .now) }
    }

    @Test(
        arguments: [([], 0), ([1, 2, 3], 2), ([3, 1, 2], 0), ([1, 3, 3], 1)] as [([Double], Int)])
    func exactlyOneNeverGivesWay(hours: [Double], first: Int) throws {
        for (index, hours) in hours.enumerated() { try setLastTurn(index, hoursAgo: hours) }
        try whileWaiting([0, 1, 2]) {
            #expect(ids.indices.filter { timesGivingWay($0) == 0 } == [first])
        }
    }

    /// Only those that hang lose their place. The order of all others stays, so each gets the same patience.
    @Test func nobodyWaitsForEverForOneThatHangs() throws {
        try whileWaiting([0, 1, 2]) {
            #expect(ids.indices.map(timesGivingWay) == [0, 2, 4])
        }
    }

    @Test func whatCannotBeReadNeverStopsABackup() throws {
        let status = saved.store(of: ids[1]).folder.appending(path: FileName.status)
        try setLastTurn(0, hoursAgo: 3)
        // The clock was wrong, so it is as if it never had a turn.
        try setLastTurn(1, hoursAgo: -9000)
        try whileWaiting([0, 1]) { #expect([0, 1].map(timesGivingWay) == [2, 0]) }
        // It gets a new status in its turn.
        try Data("{".utf8).write(to: status)
        try whileWaiting([0, 1]) { #expect([0, 1].map(timesGivingWay) == [2, 0]) }
        // It is just being removed.
        try whileWaiting([1]) {
            try saved.removeFolder(of: ids[1])
            #expect(timesGivingWay(0) == 0)
        }
        // Its folder is something else.
        try Data().write(to: saved.store(of: ids[1]).folder)
        #expect(timesGivingWay(0) == 0)
        // Nothing is there at all.
        try FileManager.default.removeItem(at: scratch.url.appending(path: "destinations"))
        #expect(timesGivingWay(0) == 0)
    }
}

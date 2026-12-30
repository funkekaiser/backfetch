import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

/// restic writes what it keeps before it deletes the old file. Without steps, a clean-up could itself fill the disk.
@Suite(.ownThreads)
struct PruneStepsTests {
    private let scratch: Scratch

    init() throws {
        scratch = try Scratch()
        try scratch.createQuickRepository()
    }

    /// The options of each `prune`, if this much space is free before the first one and after each.
    private func steps(free: [Int64], isSpaceShort: Bool = false) throws -> [String] {
        let log = scratch.path(of: "prunes")
        var runner = scratch.restic()
        runner.executable = try scratch.wrappedRestic(
            "all=\"$*\"; if [ $command = prune ]; then echo \"${all##* prune }\" >> '\(log)'; fi")
        var left = free[...]
        try Repository(restic: runner).prune(
            freeSpace: { left.popFirst() }, isSpaceShort: isSpaceShort)
        #expect(left.isEmpty)
        return try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }

    @Test func eachStepTakesHalfTheFreeSpaceAsLongAsThatHelps() throws {
        // The last step has freed less than 1%.
        #expect(
            try steps(free: [10_000_000, 20_000_000, 20_100_000])
                == ["--max-repack-size 5000000", "--max-repack-size 10000000"])
    }

    @Test func aStepThatFreesNothingIsTheLast() throws {
        #expect(
            try steps(free: [10_000_000, 9_000_000], isSpaceShort: true)
                == ["--max-unused 0 --max-repack-size 5000000"])
    }
}

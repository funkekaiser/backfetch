import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct FileSearchTests {
    private let scratch: Scratch
    private let repository: Repository
    private let source: String
    private var file: String { source + "/folder/Report [final] *$.txt" }

    init() throws {
        scratch = try Scratch()
        try scratch.createQuickRepository()
        repository = Repository(restic: scratch.restic())
        source = scratch.url.appending(path: "source").path
        try scratch.write("one", to: "source/folder/Report [final] *$.txt")
        try scratch.write("neighbour", to: "source/folder/Report f x$.txt")
        try scratch.write("deeper", to: "source/folder/folder/Report [final] *$.txt")
    }

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: URL(filePath: file))
    }

    /// Each backup is an hour after the one before, and restic compares as with files that are only in iCloud.
    @discardableResult
    private func backUp(_ label: String = "complete") throws -> Snapshot {
        let known = try repository.snapshots()
        var arguments = ResticArguments.backup(
            sources: [source], host: "mac", time: .now, parent: .nothing, exclusions: [],
            ignoreCtime: true)
        arguments.insert(contentsOf: ["--tag", label], at: 1)
        #expect(try repository.output(arguments).exit.code == 0)
        let ids = Set(known.map(\.id))
        return try #require(try repository.snapshots().first { !ids.contains($0.id) })
    }

    private func date() throws -> Date {
        try #require(
            try FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date)
    }

    @Test func findsEachVersionOnceAndRestoresIt() throws {
        let first = try backUp()
        try write("two")
        let second = try backUp("incomplete")
        // Moving a file to iCloud and back changes its ctime as well.
        #expect(chmod(file, 0o600) == 0)
        let third = try backUp("incomplete")
        try FileManager.default.removeItem(atPath: file)
        let fourth = try backUp()

        let found = try repository.versions(of: file, in: [fourth, third, second, first])
        #expect(found.unsearched == 0)
        // Two backups can have the same second.
        #expect(Set(found.versions.map(\.snapshot.isComplete)) == [true, false])
        #expect(found.versions.count == 2)
        for version in found.versions {
            let target = scratch.url.appending(path: "restored-\(version.snapshot.id)")
            #expect(
                try repository.restore(
                    [version.file.path], from: version.snapshot.id, into: target) == .complete)
            #expect(
                FileManager.default.contents(atPath: target.path + file)
                    == Data((version.snapshot.isComplete ? "one" : "two").utf8))
        }
    }

    /// As encrypted containers do.
    @Test func findsAChangeThatKeepsSizeAndDate() throws {
        let first = try backUp()
        let date = try date()
        try write("two")
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
        let second = try backUp()
        let found = try repository.versions(of: file, in: [second, first])
        #expect(Set(found.versions.map(\.snapshot.id)) == [first.id, second.id])
        #expect(Set(found.versions.map(\.file.size)) == [3])
    }

    /// restic mentions the damage in the middle of the list and reports success.
    @Test func searchesTheOthersIfOneIsDamagedOrGone() throws {
        let first = try backUp()
        let before = try Set(scratch.dataFiles().keys)
        try write("two")
        let damaged = try backUp()
        let new = try Set(scratch.dataFiles().keys).subtracting(before)
        try write("three")
        let last = try backUp()
        for path in new {
            try FileManager.default.removeItem(
                at: scratch.url.appending(path: "repo/data/\(path)"))
        }
        var other = repository
        other.restic.cacheDirectory = scratch.url.appending(path: "empty-cache")
        var found = try other.versions(of: file, in: [last, damaged, first])
        #expect(Set(found.versions.map(\.snapshot.id)) == [last.id, first.id])
        #expect(found.unsearched == 1)

        #expect(try repository.output(["forget", "--", first.id]).exit.code == 0)
        found = try other.versions(of: file, in: [last, damaged, first])
        #expect(found.versions.map(\.snapshot.id) == [last.id])
        #expect(found.unsearched == 2)
    }

    @Test func aRepositoryThatIsGoneIsAnError() throws {
        let snapshot = try backUp()
        try FileManager.default.removeItem(at: scratch.url.appending(path: "repo"))
        #expect(throws: RepositoryError.self) {
            try repository.versions(of: file, in: [snapshot])
        }
    }

    /// Either way, restic reports damage in all backups at first, and success.
    @Test(arguments: [true, false])
    func aPulledDiskOrACleanUpDuringTheSearchIsNoDamage(isPulled: Bool) throws {
        let snapshots = [try backUp(), try backUp()]
        let repo = scratch.url.appending(path: "repo").path
        var disturbed = repository
        disturbed.restic.cacheDirectory = scratch.url.appending(path: "empty-cache")
        disturbed.restic.executable = try scratch.wrappedRestic(
            """
            case "$*" in *" find "*) if [ ! -e '\(repo)-seen' ]; then
              touch '\(repo)-seen'
              mv '\(repo)/data' '\(repo)-data'
              '\(repository.restic.executable.path)' "$@"
              mv '\(repo)-data' '\(repo)/data'
              \(isPulled ? "mv '\(repo)' '\(repo)-gone'" : "")
              exit 0
            fi ;; esac
            """)
        if isPulled {
            #expect(throws: RepositoryError.self) {
                try disturbed.versions(of: file, in: snapshots)
            }
        } else {
            let found = try disturbed.versions(of: file, in: snapshots)
            #expect(found.versions.count == 1 && found.unsearched == 0)
        }
        #expect(FileManager.default.fileExists(atPath: "\(repo)-seen"))
    }

    @Test func saysHowFarItIsAndCanBeStopped() throws {
        // Always the same one, because only the number matters.
        let many = Array(repeating: try backUp(), count: 101)
        var reports: [Int] = []
        let found = try repository.versions(of: file, in: many) { reports.append($0.done) }
        #expect(reports == [0, 100, 101])
        #expect(found.versions.count == 1 && found.unsearched == 0)

        let isStopped = Mutex(false)
        var stoppable = repository
        stoppable.shouldStop = { isStopped.withLock { $0 } ? "stopped" : nil }
        #expect(throws: RepositoryError.restic(.stopped, reason: "stopped")) {
            try stoppable.versions(of: file, in: many) { report in
                isStopped.withLock { $0 = report.done == 100 }
            }
        }
    }
}

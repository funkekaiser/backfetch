import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

struct RepositoryTests {
    /// Kept here so that the folder lives as long as the test.
    private let scratch: Scratch
    private let repository: Repository
    private var source: String { scratch.url.appending(path: "source").path }

    init() throws {
        scratch = try Scratch()
        repository = Repository(restic: scratch.restic())
        try scratch.write("hello", to: "source/file.txt")
    }

    /// Runs a backup the way the app does and returns the ID of its snapshot.
    private func backUp(
        parent: String? = nil, extra: [String] = [], exitCode: Int32 = 0
    ) throws -> (id: String, messages: [BackupMessage]) {
        let arguments = ResticArguments.backup(
            sources: [source], host: "mac", time: .now,
            parent: parent.map(ResticArguments.Parent.snapshot) ?? .nothing, exclusions: extra,
            ignoreCtime: true)
        let (exit, lines) = try repository.output(arguments)
        #expect(exit.code == exitCode, "\(lines)")
        let messages = lines.map(BackupMessage.init(line:))
        let ids = messages.compactMap { message in
            if case .summary(let summary) = message { summary.snapshotID } else { nil }
        }
        return (try #require(ids.first), messages)
    }

    private func moveAway(_ path: String) throws {
        try FileManager.default.moveItem(
            at: scratch.url.appending(path: path),
            to: scratch.url.appending(path: UUID().uuidString))
    }

    // MARK: - Opening and creating

    @Test func createsOnceAndKeepsItsID() throws {
        #expect(throws: RepositoryError.self) { try repository.open() }
        let id = try repository.create()
        #expect(id.count == 64)
        #expect(throws: RepositoryError.alreadyExists) { try repository.create() }
        #expect(try repository.open() == id)
    }

    @Test func aWrongPasswordIsRecognisedAndDoesNotLeadToANewRepository() throws {
        let id = try repository.create()
        let wrong = Repository(restic: scratch.restic(password: "wrong"))
        let error = #expect(throws: RepositoryError.self) { try wrong.open() }
        guard case .restic(.wrongPassword, _) = error else {
            Issue.record("expected a wrong password, got \(String(describing: error))")
            return
        }
        #expect(throws: RepositoryError.alreadyExists) { try wrong.create() }
        #expect(try repository.open() == id)
    }

    @Test func aMissingRepositoryIsRecognisedAndNotCreated() throws {
        let calls: [() throws -> Void] = [
            { try repository.open() }, { _ = try repository.snapshots() },
            { try repository.unlockStale() }, { try repository.check(part: "1/1") },
            { try repository.prune(isSpaceShort: false) },
        ]
        for call in calls {
            let error = #expect(throws: RepositoryError.self) { try call() }
            guard case .restic(.noRepository, _) = error else {
                Issue.record("expected no repository, got \(String(describing: error))")
                continue
            }
        }
        #expect(!FileManager.default.fileExists(atPath: repository.restic.repository))
    }

    @Test func givesUpAfterTheTimeLimitAndSaysWhy() throws {
        let silent = Repository(
            restic: try scratch.fakeRestic(
                """
                echo 'Stat(<config/>) returned error, retrying after 1.5s: no such host' >&2
                trap '' INT; exec sleep 30
                """))
        let start = Date.now
        #expect(throws: RepositoryError.noAnswer(reason: "no such host")) {
            try silent.open(timeLimit: 1)
        }
        #expect(Date.now.timeIntervalSince(start) < 10)
    }

    /// The two output streams are read separately, so a warning can end up between any two lines.
    @Test func findsTheIDWithAWarningInTheMiddle() throws {
        let id = String(repeating: "ab", count: 32)
        let noisy = Repository(
            restic: try scratch.fakeRestic(
                """
                printf '{\\n  "version": 2,\\nLoad(<config/>) returned error, retrying\\n'
                printf '  "id": "\(id)",\\n  "chunker_polynomial": "3"\\n}\\n'
                """))
        #expect(try noisy.open() == id)
    }

    // MARK: - Snapshots

    /// A lookup that takes too long must not stop the backup.
    @Test func filesThatCannotBeLookedUpInTimeCountAsNotSaved() throws {
        let slow = Repository(
            restic: try scratch.fakeRestic("trap 'exit 130' INT; while :; do sleep 0.1; done"))
        #expect(try slow.files(["/a"], in: "abc", timeLimit: 1).isEmpty)
    }

    /// Only that proves that nothing is lost when the copy is removed.
    @Test func reducingKeepsTheSnapshotAndLeavesOutTheFiles() throws {
        try scratch.createQuickRepository()
        let id = try repository.label(snapshotID: backUp().id, with: "complete")
        let file = source + "/file.txt"
        #expect(try repository.files([file], in: id).map(\.path) == [file])
        let copy = try repository.reduce(parent: id, without: [file], temporaryFolder: scratch.url)
        #expect(try repository.files([file], in: copy.id).isEmpty)
        let snapshots = try repository.snapshots()
        #expect(Snapshot.parent(from: snapshots, host: "mac", now: .now)?.id == id)
        #expect(Snapshot.leftovers(in: snapshots) == [copy])
        // Even if it is asked to, it does not remove a backup.
        try repository.remove(reducedParents: snapshots)
        #expect(try repository.snapshots().map(\.id) == [id])
    }

    /// restic tries for 15 minutes to read a file that gives an error.
    @Test func aSnapshotThatCannotBeReadInTimeDoesNotHideTheOthers() throws {
        try scratch.createQuickRepository()
        let (intact, bad) = (try backUp().id, try backUp().id)
        var slow = repository
        slow.restic.executable = try scratch.wrappedRestic(
            """
            for last in "$@"; do :; done
            if [ $command = snapshots ] && [ $last != \(intact) ]; then
              trap 'exit 130' INT; while :; do sleep 0.1; done
            fi
            """)
        slow.shortCommandLimit = 5
        let (snapshots, areSomeUnreadable) = try slow.readableSnapshots()
        #expect(snapshots.map(\.id) == [intact] && areSomeUnreadable)
        #expect(try scratch.calls(of: "snapshots") == 3)
        #expect(try !repository.readableSnapshots().areSomeUnreadable)
        #expect(Set(try repository.snapshots().map(\.id)) == [intact, bad])
    }

    @Test func aFailureToWriteATemporaryFileIsExplained() {
        let error = #expect(throws: NotStarted.self) {
            try Repository.withPatternFile(
                for: ["/a"], in: scratch.url.appending(path: "missing")
            ) { _ in }
        }
        #expect(error?.description.hasPrefix("Backfetch could not write a temporary file") == true)
    }

    @Test func labellingReturnsTheNewID() throws {
        try scratch.createQuickRepository()
        let old = try backUp().id
        let new = try repository.label(snapshotID: old, with: "complete")
        #expect(new != old)
        #expect(throws: RepositoryError.self) { try repository.confirm(snapshotID: old) }
        let snapshots = try repository.snapshots()
        #expect(snapshots.map(\.id) == [new])
        #expect(snapshots.map(\.tags) == [["backfetch", "complete"]])
        #expect(throws: RepositoryError.self) {
            try repository.label(snapshotID: old, with: "complete")
        }
    }

    /// restic keeps a copy of every snapshot in its cache on this Mac.
    @Test func aSnapshotThatIsOnlyIntactInTheCacheIsNotConfirmed() throws {
        try scratch.createQuickRepository()
        let id = try backUp().id
        #expect(try repository.confirm(snapshotID: id).id == id)
        #expect(throws: RepositoryError.self) {
            try repository.confirm(snapshotID: String(id.prefix(8)))
        }
        let file = "repo/snapshots/\(id)"
        try moveAway(file)
        try scratch.write("damaged", to: file)
        #expect(throws: RepositoryError.self) { try repository.confirm(snapshotID: id) }
        try moveAway(file)
        #expect(throws: RepositoryError.self) { try repository.confirm(snapshotID: id) }
    }

    /// `forget` alone does not free anything, and neither does a failed backup clean up after itself.
    @Test func pruneFreesTheSpaceOfDataThatNoSnapshotUses() throws {
        try scratch.createQuickRepository()
        let kept = try backUp().id
        let before = Set(try scratch.dataFiles().keys)
        try scratch.writeRandomFile("source/big", megabytes: 5)
        let removed = try backUp().id
        #expect(try repository.output(["forget", removed]).exit.code == 0)
        #expect(try scratch.dataFiles().values.reduce(0, +) > 5_000_000)
        try repository.prune(isSpaceShort: false)
        #expect(Set(try scratch.dataFiles().keys) == before)
        #expect(try repository.snapshots().map(\.id) == [kept])
        try repository.check(part: "1/1")
    }

    // MARK: - Locks and damage

    @Test func removesTheLockOfAKilledResticButNotOneInUse() throws {
        try scratch.createQuickRepository()
        // Started directly: the runner sends the password and then closes stdin, but this backup
        // has to stay open.
        let holder = Process()
        holder.executableURL = repository.restic.executable
        holder.arguments = [
            "--repo", repository.restic.repository, "backup", "--stdin", "--stdin-filename", "x",
        ]
        holder.environment = [
            "RESTIC_PASSWORD": repository.restic.password,
            "RESTIC_CACHE_DIR": repository.restic.cacheDirectory.path,
        ]
        holder.standardInput = Pipe()
        holder.standardOutput = FileHandle.nullDevice
        holder.standardError = FileHandle.nullDevice
        try holder.run()
        defer { if holder.isRunning { kill(holder.processIdentifier, SIGKILL) } }
        let locks = scratch.url.appending(path: "repo/locks").path
        let deadline = Date.now.addingTimeInterval(10)
        while try FileManager.default.contentsOfDirectory(atPath: locks).isEmpty, .now < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }

        func expectLocked() {
            let error = #expect(throws: RepositoryError.self) {
                try repository.prune(isSpaceShort: false)
            }
            guard case .restic(.locked, _) = error else {
                Issue.record("expected a lock, got \(String(describing: error))")
                return
            }
        }
        try repository.unlockStale()
        expectLocked()
        kill(holder.processIdentifier, SIGKILL)
        holder.waitUntilExit()
        expectLocked()
        try repository.unlockStale()
        try repository.prune(isSpaceShort: false)
    }

    /// Real output of `restic check` for a server that refuses the key.
    @Test func aServerThatCannotBeReachedIsNotReportedAsDamage() throws {
        let unreachable = Repository(
            restic: try scratch.fakeRestic(
                #"""
                cat <<'END'
                {"message_type":"error","message":"subprocess ssh: x: Permission denied (publickey).\n"}
                {"message_type":"summary","num_errors":1,"broken_packs":null}
                {"message_type":"exit_error","code":1,"message":"Fatal: unable to open repository"}
                END
                exit 1
                """#))
        #expect(
            throws: RepositoryError.restic(
                .other(1), reason: "x: Permission denied (publickey).")
        ) { try unreachable.check(part: "1/1") }
    }

    /// Real output for a server that greets everyone, shortened.
    @Test func aGreetingFromTheServerDoesNotHideTheDamage() throws {
        let damaged = Repository(
            restic: try scratch.fakeRestic(
                #"""
                case "$*" in *config*) printf '"id": "%064d"' 0; exit ;; esac
                cat <<'END'
                {"message_type":"error","message":"subprocess ssh: Authorized users only\n"}
                {"message_type":"error","message":"pack bfdec03a: does not exist\n"}
                {"message_type":"exit_error","code":1,"message":"Fatal: repository contains errors"}
                END
                exit 1
                """#))
        #expect(throws: RepositoryError.damaged("pack bfdec03a: does not exist")) {
            try damaged.check(part: "1/1")
        }
    }

    @Test func theCheckFindsAMissingDataFile() throws {
        try scratch.createQuickRepository()
        _ = try backUp()
        try repository.check(part: "1/1")
        let data = scratch.url.appending(path: "repo/data").path
        let packs = try FileManager.default.subpathsOfDirectory(atPath: data)
            .filter { $0.count > 64 }
        try moveAway("repo/data/\(#require(packs.first))")
        let error = #expect(throws: RepositoryError.self) { try repository.check(part: "1/1") }
        guard case .damaged(let detail) = error else {
            Issue.record("expected damage, got \(String(describing: error))")
            return
        }
        #expect(detail.contains("does not exist"))
    }
    /// The size and the name of the file are the same as before, so only reading it helps. Each check has to
    /// find it again, or the second one would take back what the first one has found.
    @Test func theCheckFindsDataThatHasGoneBadOnceItsTurnComes() throws {
        try scratch.createQuickRepository()
        try scratch.writeRandomFile("source/big", megabytes: 1)
        _ = try backUp()
        // The one with the contents. Lists of files are read by every check.
        let name = try #require(try scratch.dataFiles().max { $0.value < $1.value }).key
        let path = scratch.path(of: "repo/data/" + name)
        #expect(chmod(path, 0o600) == 0)
        var data = try Data(contentsOf: URL(filePath: path))
        data[1000] ^= 1
        try data.write(to: URL(filePath: path))
        let byte = try #require(Int((name as NSString).lastPathComponent.prefix(2), radix: 16))
        let disk = Destination.folder(try .init(volume: UUID(), path: "repo"))
        for _ in 1...2 {
            #expect(throws: RepositoryError.self) {
                try repository.check(part: disk.checkPart(cleanChecks: byte % 12))
            }
        }
        // Any other part is fine.
        try repository.check(part: disk.checkPart(cleanChecks: byte % 12 + 1))
    }
}

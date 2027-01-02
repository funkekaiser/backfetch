import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct RestoreTests {
    private var incomplete: URL { scratch.url.appending(path: "restored (incomplete)") }
    /// Kept here so that the folder lives as long as the test.
    private let scratch: Scratch
    private let repository: Repository
    private let source: String
    private var target: URL { scratch.url.appending(path: "restored") }

    init() throws {
        scratch = try Scratch()
        repository = Repository(restic: scratch.restic())
        source = scratch.url.appending(path: "source").path
        try scratch.write("plain", to: "source/plain")
        #expect(try repository.output(["init"]).exit.code == 0)
    }

    private func backUp() throws -> String {
        let arguments = ResticArguments.backup(
            sources: [source], host: "mac", time: .now, parent: .nothing, exclusions: [],
            ignoreCtime: true)
        let (exit, lines) = try repository.output(arguments)
        #expect(exit.code == 0)
        // Not the newest in the list, because two can have the same time.
        let ids = lines.compactMap { line in
            if case .summary(let id) = BackupMessage(line: line) { id } else { nil }
        }
        return try #require(ids.first)
    }

    /// Foundation's file functions change the spelling of "ü", so this uses the system call.
    private func writeRaw(_ name: String) throws {
        let file = Darwin.open("\(source)/\(name)", O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard file >= 0 else { throw POSIXFailure("open") }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        try handle.write(contentsOf: Data("content of \(name)".utf8))
        try handle.close()
    }

    /// Bytes, because two spellings of "ü" are equal as strings.
    private func names(in folder: String) throws -> Set<[UInt8]> {
        guard let stream = opendir(folder) else { throw POSIXFailure("opendir") }
        defer { closedir(stream) }
        var names: Set<[UInt8]> = []
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            names.insert(
                withUnsafeBytes(of: entry.pointee.d_name) { Array($0.prefix(length)) })
        }
        return names.subtracting([Array(".".utf8), Array("..".utf8)])
    }

    /// Every odd name has a neighbour that a badly escaped pattern would match as well, or instead.
    @Test func restoresExactlyTheRequestedFilesWhateverTheirNames() throws {
        let odd = [
            "a b", "end ", "[x]", "s*r", "*", "**", "q?", "back\\slash", "\\*", "$HOME", "$$",
            "new\nline", "\u{FC}ber", "scho\u{308}n", "nb\u{A0}", "cr\r", "#h", "!n", "-dash",
        ]
        let neighbours = [
            "end", "x", "star", "qu", "backslash", "$", "new line", "newline", "uber", "nb", "cr",
        ]
        for name in odd + neighbours { try writeRaw(name) }
        #expect(try names(in: source).isSuperset(of: odd.map { Array($0.utf8) }))

        let result = try repository.restore(
            odd.map { "\(source)/\($0)" }, from: backUp(), into: target)
        #expect(result == .complete)
        #expect(try names(in: target.path + source) == Set(odd.map { Array($0.utf8) }))
        for name in odd {
            let content = FileManager.default.contents(atPath: "\(target.path)\(source)/\(name)")
            #expect(content == Data("content of \(name)".utf8), "\(name)")
        }
    }

    @Test func restoresAFolderWithEverythingInIt() throws {
        try scratch.write("1", to: "source/Fotos [ü]* $x/deep/er/1.txt")
        try scratch.write("2", to: "source/Fotos [ü]* $x/2.txt")
        let folder = "\(source)/Fotos [ü]* $x"
        // As the snapshot spells it: Foundation created the folder.
        let stored = folder.decomposedStringWithCanonicalMapping
        #expect(
            try repository.restore([stored + "/", source + "/plain"], from: backUp(), into: target)
                == .complete)
        #expect(
            FileManager.default.contentsEqual(atPath: folder, andPath: target.path + folder))
        #expect(
            FileManager.default.contentsEqual(
                atPath: source + "/plain", andPath: target.path + source + "/plain"))
    }

    @Test func restoresAWholeSnapshot() throws {
        #expect(try repository.restore(["/"], from: backUp(), into: target) == .complete)
        #expect(
            FileManager.default.contentsEqual(atPath: source, andPath: target.path + source))
    }

    @Test func restoresALinkThatPointsNowhere() throws {
        try FileManager.default.createSymbolicLink(
            atPath: source + "/link", withDestinationPath: "nowhere")
        #expect(
            try repository.restore([source + "/link"], from: backUp(), into: target) == .complete)
    }

    /// restic cannot leave a lock on a read-only disk and tries for 15 minutes.
    @Test func restoresFromARepositoryThatCannotBeWrittenTo() throws {
        let id = try backUp()
        let locks = scratch.url.appending(path: "repo/locks").path
        #expect(chmod(locks, 0o500) == 0)
        defer { chmod(locks, 0o700) }
        #expect(try repository.snapshots().map(\.id) == [id])
        #expect(try repository.restore([source], from: id, into: target) == .complete)
        try repository.check()
    }

    /// The power can fail during a check, which locks the repository for all others.
    @Test func restoresAlthoughAnInterruptedCheckHasLeftItsLock() throws {
        try Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) })
            .write(to: URL(filePath: source + "/big"))
        let id = try backUp()
        let check = try scratch.startSlowRestic(["check", "--read-data"])
        check.send(SIGKILL)
        #expect(check.waitForExit(seconds: 10))
        let locks = scratch.url.appending(path: "repo/locks").path
        try #require(try FileManager.default.contentsOfDirectory(atPath: locks).count == 1)
        #expect(try repository.restore([source], from: id, into: target) == .complete)
    }

    /// Only locks of programs that have ended are removed.
    @Test func doesNotRestoreDuringACheck() throws {
        try Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) })
            .write(to: URL(filePath: source + "/big"))
        let id = try backUp()
        let check = try scratch.startSlowRestic(["check", "--read-data"])
        defer {
            check.send(SIGKILL)
            _ = check.waitForExit(seconds: 10)
        }
        #expect {
            try repository.restore([source], from: id, into: target)
        } throws: {
            guard case .restic(.locked, _) = $0 as? RepositoryError else { return false }
            return true
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// The last files can be cut off, under their right names.
    @Test func aStoppedRestoreLooksUnfinished() throws {
        try scratch.writeRandomFile("source/big", megabytes: 100)
        let id = try backUp()
        var slow = repository
        slow.restic.executable = try scratch.wrappedRestic(#"set -- --limit-download 10000 "$@""#)
        let unfinished = RestoreResult.unfinished(target)
        let file = unfinished.path + source + "/big"
        slow.shouldStop = { FileManager.default.fileExists(atPath: file) ? "stopped" : nil }
        #expect(throws: RepositoryError.restic(.stopped, reason: "stopped")) {
            try slow.restore([source], from: id, into: target)
        }
        #expect(FileManager.default.fileExists(atPath: file))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        // The next one gets the name.
        try FileManager.default.removeItem(at: unfinished)
        #expect(try repository.restore([source], from: id, into: target) == .complete)
        #expect(!FileManager.default.fileExists(atPath: unfinished.path))
    }

    // MARK: - Never overwriting

    @Test func refusesAFolderThatExists() throws {
        let id = try backUp()
        try scratch.write("mine", to: "restored/mine.txt")
        #expect(throws: RestoreError.folderExists(target.path)) {
            try repository.restore([source], from: id, into: target)
        }
        #expect(try names(in: target.path) == [Array("mine.txt".utf8)])

        let link = scratch.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: scratch.url.appending(path: "nowhere"))
        #expect(throws: RestoreError.folderExists(link.path)) {
            try repository.restore([source], from: id, into: link)
        }
    }

    /// Before the restore, and not only when it is known which of its names the folder gets.
    @Test func refusesAFolderIfOneOfItsOtherNamesIsTaken() throws {
        let id = try backUp()
        for name in ["restored (incomplete)", "restored (not finished)"] {
            try scratch.write("mine", to: "\(name)/mine.txt")
            let taken = scratch.path(of: name)
            #expect(throws: RestoreError.folderExists(taken)) {
                try repository.restore([source], from: id, into: target)
            }
            #expect(try names(in: taken) == [Array("mine.txt".utf8)])
            #expect(!FileManager.default.fileExists(atPath: target.path))
            try FileManager.default.removeItem(atPath: taken)
        }
    }

    /// Somebody else can make a folder with the final name meanwhile. The message then has to say how the restore went,
    /// because the name of the folder does not.
    @Test func saysHowItWentIfTheFolderCannotGetItsName() throws {
        let id = try backUp()
        for (paths, name, words) in [
            ([source], "restored", "Everything is restored"),
            (
                [source, source + "/missing"], "restored (incomplete)",
                "Not everything could be restored"
            ),
        ] {
            var repository = repository
            repository.restic.onOutput = { [scratch] line in
                guard line.contains(#""message_type":"summary""#) else { return }
                #expect(throws: Never.self) { try scratch.write("mine", to: "\(name)/mine.txt") }
            }
            let error = try #require(throws: RestoreFolderProblem.self) {
                try repository.restore(paths, from: id, into: target)
            }
            #expect(error.description.hasPrefix(words))
            #expect(error.description.contains("restored (not finished)”"))
            #expect(try names(in: scratch.path(of: name)) == [Array("mine.txt".utf8)])
            for folder in [name, "restored (not finished)"] {
                try FileManager.default.removeItem(at: scratch.url.appending(path: folder))
            }
        }
    }

    // MARK: - Reporting gaps

    @Test func saysThatNothingWasRestoredIfTheNewFolderCannotBeMade() throws {
        let place = scratch.path(of: "locked")
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        #expect(chmod(place, 0o500) == 0)
        defer { chmod(place, 0o700) }
        #expect {
            try repository.restore(
                [source + "/plain"], from: backUp(), into: URL(filePath: place + "/new"))
        } throws: {
            let why = Explanation($0)
            return why.words.contains("Nothing was restored")
                && why.words.contains("Choose another place")
                && why.details?.contains("Permission denied") == true
        }
    }

    @Test func reportsARequestedPathThatIsNotInTheSnapshot() throws {
        let missing = source + "/missing"
        #expect(
            try repository.restore([source + "/plain", missing], from: backUp(), into: target)
                == .incomplete(
                    missed: [
                        .init(path: missing, reason: "It is not in this backup.", isOurs: true)
                    ],
                    reason: nil))
        #expect(try names(in: incomplete.path + source) == [Array("plain".utf8)])
    }

    /// Most Mac disks ignore case and restic does not. "FOTOS" matches nothing, but it seems to be
    /// there once a part of "Fotos" has been restored.
    @Test func reportsAFolderThatIsOnlyThereInAnotherSpelling() throws {
        try scratch.write("1", to: "source/Fotos/1")
        try scratch.write("2", to: "source/Fotos/2")
        let wrong = source + "/FOTOS"
        #expect(
            try repository.restore([wrong, source + "/Fotos/1"], from: backUp(), into: target)
                == .incomplete(
                    missed: [.init(path: wrong, reason: "It is not in this backup.", isOurs: true)],
                    reason: nil))
    }

    @Test func leavesNoFolderBehindWhenNothingWasRestored() throws {
        let id = try backUp()
        #expect(throws: RestoreError.notInSnapshot(["/missing"])) {
            try repository.restore(["/missing"], from: id, into: target)
        }
        #expect(throws: RepositoryError.self) {
            try repository.restore(
                [source], from: String(repeating: "0", count: 64), into: target)
        }
        #expect(throws: RestoreError.nothingRequested) {
            try repository.restore([], from: id, into: target)
        }
        #expect(throws: RestoreError.invalidPath("plain")) {
            try repository.restore(["plain"], from: id, into: target)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func saysThatStoredDataIsGone() throws {
        try scratch.writeRandomFile("source/big", megabytes: 20)
        let id = try backUp()
        try FileManager.default.removeItem(atPath: largestPack())
        let result = try repository.restore([source], from: id, into: target)
        let why = try #require(result.explanation)
        #expect(why.words.contains(KnownCause.missingData.words), "\(why)")
    }

    @Test func reportsAFileThatIsDamagedInTheRepository() throws {
        // Of several parts, so that restic writes those that are intact.
        try scratch.writeRandomFile("source/big", megabytes: 20)
        let id = try backUp()
        try damageTheLargestPack()

        let result = try repository.restore([source], from: id, into: target)
        guard case .incomplete(let missed, .some) = result else {
            Issue.record("expected incomplete with a reason, got \(result)")
            return
        }
        #expect(missed.map(\.path) == [source + "/big"])
        // The damaged file has its right name and size. So the folder has to say it, also when nobody remembers the
        // message any more.
        let damaged = incomplete.path + source + "/big"
        #expect(FileManager.default.contents(atPath: damaged)?.count == 20_000_000)
        #expect(!FileManager.default.contentsEqual(atPath: source + "/big", andPath: damaged))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: RestoreResult.unfinished(target).path))
        #expect(
            FileManager.default.contentsEqual(
                atPath: source + "/plain", andPath: incomplete.path + source + "/plain"))
    }

    private func largestPack() throws -> String {
        let data = scratch.url.appending(path: "repo/data").path
        let packs = try FileManager.default.subpathsOfDirectory(atPath: data).map {
            data + "/" + $0
        }
        return try #require(
            try packs.max {
                try FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int ?? 0
                    < FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int ?? 0
            })
    }

    private func damageTheLargestPack() throws {
        let largest = try largestPack()
        #expect(chmod(largest, 0o600) == 0)
        let handle = try #require(FileHandle(forWritingAtPath: largest))
        // In the large file, so that the small one stays intact even if it is in the same pack.
        try handle.seek(toOffset: 100_000)
        try handle.write(contentsOf: Data(repeating: 0, count: 64))
        try handle.close()
    }
}

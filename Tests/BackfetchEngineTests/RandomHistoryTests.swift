import BackfetchCore
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Many backups over months, with a made-up clock and everything that can go wrong. After each one, a simple
/// model looks at the repository from outside, without asking the code under test.
///
/// `make stress` runs more and longer histories.
struct RandomHistoryTests {
    @Test func nothingIsLostWhateverHappens() {
        func number(_ name: String, _ standard: Int) -> Int {
            ProcessInfo.processInfo.environment[name].flatMap(Int.init) ?? standard
        }
        let first = number("STRESS_FIRST", 1)
        let steps = number("STRESS_STEPS", 14)
        let next = Mutex(first)
        let end = first + number("STRESS_SEEDS", 16)
        // Threads of our own, because most of the time is spent waiting for restic.
        let group = DispatchGroup()
        let failures = Mutex<[String]>([])
        let counts = Mutex<[String: Int]>([:])
        for _ in 0..<number("STRESS_THREADS", 16) {
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                while true {
                    let seed = next.withLock { seed in
                        defer { seed += 1 }
                        return seed
                    }
                    if seed >= end { return }
                    var history: RandomHistory?
                    do {
                        let new = try RandomHistory(seed: UInt64(seed))
                        history = new
                        defer { new.unlockEverything() }
                        // Without a pool, every file that Foundation opens would stay open.
                        for _ in 0..<steps { try autoreleasepool { try new.step() } }
                        try new.checkEverything()
                    } catch {
                        let log = history?.log.joined(separator: "\n") ?? ""
                        failures.withLock { $0.append("seed \(seed): \(error)\n\(log)") }
                    }
                    if let history {
                        counts.withLock { $0.merge(history.counts, uniquingKeysWith: +) }
                    }
                }
            }
        }
        group.wait()
        for failure in failures.withLock({ $0 }) { Issue.record("\(failure)") }
        let total = counts.withLock { $0 }
        print("random histories:", total.sorted { $0.key < $1.key }.map { "\($0) \($1)" })
        // Otherwise the test would prove nothing.
        #expect(total["tidy-ups", default: 0] > 0 && total["removed backups", default: 0] > 0)
    }
}

/// The same numbers for the same seed. (SplitMix64)
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct Violation: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

private final class RandomHistory {
    private struct Saved {
        var time: Date
        var tags: Set<String>
        var original: String?
        var isCopyOfParent: Bool {
            tags.contains("rewrite") && time.timeIntervalSince1970 == 946_684_800
        }
        var label: String { tags.sorted().joined(separator: ",") }
    }

    private enum Damage {
        /// The file was moved away.
        case missing(String)
        /// The file has other contents now.
        case changed(String, original: Data)

        var file: String {
            switch self {
            case .missing(let file), .changed(let file, _): file
            }
        }
    }

    private struct Call {
        var command: String
        var exitCode: Int
        var arguments: String
        /// "forget" for old backups, not for the copy of a parent.
        var removesBackups: Bool { command == "forget" && arguments.contains("--keep-") }
    }

    private(set) var log: [String] = []
    private(set) var counts: [String: Int] = [:]

    private let scratch: Scratch
    private let store: JSONStore
    private let restic: ResticRunner
    private var job: BackupJob
    private var random: SeededGenerator

    // What is on the "Mac". Paths are relative to the temporary folder.
    private var files: [String: String] = [:]
    private var iCloudFiles: Set<String> = []
    private var locked: Set<String> = []
    private var isDiskConnected = true

    private var realTime: Date
    private var clockError: TimeInterval = 0
    private var damage: Damage?

    // What is in the repository.
    private var saved: [String: Saved] = [:]
    /// The files as they were at the time of each backup.
    private var contents: [Date: [String: String]] = [:]
    /// All backups there ever were, by label.
    private var everSaved: [String: Set<Date>] = [:]
    /// Lost through damage, or removed by the user of this story.
    private var gone: Set<Date> = []
    private var gapOfLabel: [String: Set<String>] = [:]
    private var lastTidyUp: Date?
    /// The first backup since the last trouble, or nil while there is some.
    private var calmSince: Date? = .distantPast
    private var lastProblem: String?

    init(seed: UInt64) throws {
        random = SeededGenerator(state: seed)
        scratch = try Scratch()
        store = try JSONStore(folder: scratch.url.appending(path: "Application Support"))
        try scratch.createQuickRepository()
        restic = scratch.restic()
        let secrets = InMemorySecretStore()
        try secrets.add("test-password", for: SecretName.recoveryKey)
        job = BackupJob(
            store: store, secrets: secrets,
            // Every call leaves a line. "control" is what goes wrong this time.
            restic: try scratch.fakeRestic(
                """
                for argument in "$@"; do case "$argument" in
                  backup|cat|check|forget|list|ls|prune|rewrite|snapshots|tag|unlock) command=$argument; break ;;
                esac; done
                real='\(scratch.restic().executable.path)'
                all="$*"
                note() { echo "$command $1 $all" >> '\(scratch.path(of: "calls"))'; exit $1; }
                run_and_kill() { "$real" "$@" <&0 & sleep $after; kill -9 $!; wait $! 2>/dev/null; }
                . '\(scratch.path(of: "control"))'
                "$real" "$@"
                code=$?
                note $code
                """
            ).executable,
            cacheDirectory: scratch.url.appending(path: "cache"), home: scratch.path(of: "home"))
        job.iCloud = .standIn
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = { _ in }
        // In the past, all files are newer than the last backup, and are read again each time. In the
        // future, none is.
        realTime = Date(
            timeIntervalSince1970: seed.isMultiple(of: 2) ? 1_500_000_000 : 4_102_444_800)
        for number in 0..<6 {
            try write("source/folder\(number % 2)/file\(number)")
            try write("disk/file\(number)")
        }
        let destination = Destination.folder(
            try Volumes.destination(for: scratch.url.appending(path: "repo")))
        try store.write(
            Configuration(
                destination: destination,
                repositoryID: try Repository(restic: restic).open(), host: try ThisMac.id(),
                sources: ["source", "disk"].map { scratch.path(of: $0) }, exclusions: []),
            to: FileName.config)
    }

    // MARK: - One step

    func step() throws {
        try changeFiles()
        try changeClock()
        try changeRepository()
        let time = Date(
            timeIntervalSince1970: (realTime + clockError).timeIntervalSince1970.rounded(.down))
        job.now = { time }
        let hasLittleSpace = chance(0.05)
        job.freeSpace = { hasLittleSpace ? 40 : 100_000_000_000 }

        let problem = try chooseProblem()
        let marker = scratch.path(of: "waiting")
        let statusBefore = try? Data(contentsOf: store.folder.appending(path: FileName.status))
        for name in ["calls", "seen"] {
            try? FileManager.default.removeItem(atPath: scratch.path(of: name))
        }
        log.append(
            "\(time.formatted(.iso8601)) error \(Int(clockError)) problem: \(problem ?? "none") "
                + "locked: \(locked.sorted()) disk: \(isDiskConnected) space: \(!hasLittleSpace) "
                + "damage: \(damage.map { "\($0.file)" } ?? "none")")
        let status = try job.run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "stopped" : nil
        })
        try? FileManager.default.removeItem(atPath: marker)
        if problem == "unplugged after the scan" { isDiskConnected = !exists("disk-away") }
        let calls = try calls()
        log.append(
            "  -> \(status.lastAttempt.map { describe($0.outcome) } ?? "") "
                + "damage: \(status.damage ?? "none") problem: \(status.tidyUpProblem ?? "none")\n     "
                + calls.map { "\($0.command) \($0.exitCode)" }.joined(separator: ", "))
        try verify(status, calls, time: time, problem: problem, hasLittleSpace: hasLittleSpace)
        if let statusBefore, chance(0.03) {
            // As if Backfetch had crashed before it saved anything.
            log.append("  the status is lost")
            try statusBefore.write(to: store.folder.appending(path: FileName.status))
        }
    }

    private func describe(_ outcome: Status.Outcome) -> String {
        guard case .incomplete(let missed) = outcome else { return "\(outcome)" }
        return "incomplete: "
            + missed.map { String($0.path.dropFirst(scratch.url.path.count)) }.description
    }

    // MARK: - What happens on the Mac

    private func chance(_ probability: Double) -> Bool {
        Double.random(in: 0..<1, using: &random) < probability
    }

    private func pick<T>(_ items: some Collection<T>) -> T? { items.randomElement(using: &random) }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: scratch.path(of: path))
    }

    private func write(_ path: String) throws {
        let text = String((0..<30).map { _ in pick("abcdefghijklmnopqrstuvwxyz") ?? "a" })
        try scratch.write(text, to: path)
        files[path] = text
    }

    private func isLocked(_ path: String) -> Bool {
        locked.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func changeFiles() throws {
        if chance(isDiskConnected ? 0.05 : 0.3) {
            isDiskConnected.toggle()
            let (from, to) = isDiskConnected ? ("disk-away", "disk") : ("disk", "disk-away")
            try FileManager.default.moveItem(
                atPath: scratch.path(of: from), toPath: scratch.path(of: to))
        }
        let reachable = files.keys.sorted().filter {
            !isLocked($0) && (isDiskConnected || !$0.hasPrefix("disk/"))
        }
        for path in reachable where chance(0.15) {
            if chance(0.25) {
                try FileManager.default.removeItem(atPath: scratch.path(of: path))
                files[path] = nil
                iCloudFiles.remove(path)
            } else {
                try write(path)
            }
        }
        for folder in ["source/folder0", "source/folder1", "disk"]
        where chance(0.3) && (folder != "disk" || isDiskConnected) {
            let path = folder + "/file\(Int.random(in: 0..<10, using: &random))"
            if !isLocked(path) { try write(path) }
        }
        for path in reachable where files[path] != nil && chance(0.05) {
            let isInICloud = !iCloudFiles.contains(path)
            try scratch.setICloudOnly(path, isInICloud)
            if isInICloud { iCloudFiles.insert(path) } else { iCloudFiles.remove(path) }
        }
        // The same few again and again, so that several backups miss the same.
        for path in ["source/folder0", "source/folder1/file1", "source/folder1/file3"]
        where chance(locked.contains(path) ? 0.3 : 0.04) {
            if locked.contains(path) {
                chmod(scratch.path(of: path), 0o755)
                locked.remove(path)
            } else if files[path] != nil || path == "source/folder0" {
                chmod(scratch.path(of: path), 0)
                locked.insert(path)
            }
        }
    }

    func unlockEverything() {
        for path in locked { chmod(scratch.path(of: path), 0o755) }
    }

    private func changeClock() throws {
        let hour = 3600.0
        realTime +=
            (pick([0.1, 0.1, 0.1, 0.2, 0.3, 0.5, 1, 1, 2, 5, 24, 72, 8 * 24, 31 * 24]) ?? 1) * hour
            // So that no two backups have the same time.
            + Double(Int.random(in: 1..<300, using: &random))
        if clockError == 0, chance(0.06) {
            clockError = (pick([-400, -40, -3, -0.2, 0.2, 3, 40, 400]) ?? 0) * 24 * hour
        } else if clockError != 0, chance(0.4) {
            clockError = 0
        }
        // Somebody deals with a backup from the future. Otherwise nothing would be removed any more.
        let future = saved.filter { $0.value.time > realTime }
        if clockError == 0, damage == nil, !future.isEmpty, chance(0.3) {
            log.append("  the user removes \(future.count) backups from the future")
            _ = try run(["unlock"])
            try require(try run(["forget", "--"] + future.keys).code == 0, "forget by hand failed")
            forgetAbout(Set(future.keys))
        }
    }

    // MARK: - What happens to the repository

    private func changeRepository() throws {
        if let damage {
            if chance(0.35) { try repair(damage) }
            return
        }
        guard chance(0.08), let kind = pick(["data", "data", "index", "snapshots"]) else { return }
        let folder = scratch.path(of: "repo/" + kind)
        let names = try FileManager.default.subpathsOfDirectory(atPath: folder)
            .filter { ($0 as NSString).lastPathComponent.count == 64 }.sorted()
        guard let name = pick(names) else { return }
        let file = "repo/\(kind)/\(name)"
        let path = scratch.path(of: file)
        if chance(0.5) {
            try FileManager.default.moveItem(atPath: path, toPath: scratch.path(of: "away"))
            damage = .missing(file)
        } else {
            let original = try Data(contentsOf: URL(filePath: path))
            var bytes = original
            bytes[Int.random(in: 0..<bytes.count, using: &random)] ^= 0x10
            chmod(path, 0o600)
            try bytes.write(to: URL(filePath: path))
            damage = .changed(file, original: original)
        }
        count("damaged files")
    }

    /// The file comes back, unless it was removed for good in the meantime or restic has cleaned up without
    /// it.
    private func repair(_ damage: Damage) throws {
        log.append("  repair of \(damage.file)")
        switch damage {
        case .missing(let file):
            try FileManager.default.moveItem(
                atPath: scratch.path(of: "away"), toPath: scratch.path(of: file))
        case .changed(let file, let original):
            if exists(file) { try original.write(to: URL(filePath: scratch.path(of: file))) }
        }
        self.damage = nil
    }

    /// A shell script that steps in when Backfetch starts restic.
    private func chooseProblem() throws -> String? {
        let problems = [
            "no label": "[ $command != tag ] || note 1",
            "crash while labelling": """
            if [ $command = tag ]; then
              cp -Rp '\(scratch.path(of: "repo/snapshots"))' '\(scratch.path(of: "before"))'
              "$real" "$@"
              cp -Rpn '\(scratch.path(of: "before"))/' '\(scratch.path(of: "repo/snapshots"))'
              rm -rf '\(scratch.path(of: "before"))'
              note 1
            fi
            """,
            "stopped check": """
            if [ $command = check ]; then
              trap 'note 130' INT; touch '\(scratch.path(of: "waiting"))'
              while :; do sleep 0.1; done
            fi
            """,
            "check without an answer": "[ $command != check ] || note 1",
            "damage in the first check only": """
            if [ $command = check ] && [ ! -e '\(scratch.path(of: "seen"))' ]; then
              touch '\(scratch.path(of: "seen"))'
              printf '%s\n' '{"message_type":"exit_error","code":1,"message":"Fatal: repository contains errors"}'
              note 1
            fi
            """,
            "copy of the parent stays":
                "[ $command != forget ] || case \"$*\" in *--keep-*) ;; *) note 1; esac",
            "killed forget": killed("forget"),
            "killed prune": killed("prune"),
            "killed backup": killed("backup"),
            "unplugged after the scan": """
            if [ $command = backup ] && [ -e '\(scratch.path(of: "disk"))' ]; then
              mv '\(scratch.path(of: "disk"))' '\(scratch.path(of: "disk-away"))'
            fi
            """,
        ]
        // Without a label several times in a row, or there would never be enough of them to remove one.
        let name =
            lastProblem == "no label" && chance(0.75)
            ? lastProblem : chance(0.35) ? pick(problems.keys.sorted()) : nil
        lastProblem = name
        try scratch.write((name.flatMap { problems[$0] } ?? ":") + "\n", to: "control")
        return name
    }

    private func killed(_ command: String) -> String {
        let after = Double.random(in: 0.02..<0.4, using: &random)
        return
            "if [ $command = \(command) ]; then after=\(after); run_and_kill \"$@\"; note 137; fi"
    }

    // MARK: - Looking from outside

    private func count(_ name: String, _ number: Int = 1) { counts[name, default: 0] += number }

    private func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Violation(message()) }
    }

    /// The real restic, without anything in between and without its cache.
    private func run(_ arguments: [String]) throws -> (code: Int32, lines: [String]) {
        let lines = Lines()
        let exit = try restic.run(["--no-cache"] + arguments, onLine: lines.add)
        return (exit.code, lines.all)
    }

    private func calls() throws -> [Call] {
        guard exists("calls") else { return [] }
        return try String(contentsOfFile: scratch.path(of: "calls"), encoding: .utf8)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                return Call(command: parts[0], exitCode: Int(parts[1]) ?? -1, arguments: parts[2])
            }
    }

    private func forgetAbout(_ ids: Set<String>) {
        for id in ids {
            if let time = saved[id]?.time { gone.insert(time) }
            saved[id] = nil
        }
    }

    /// Reads the snapshots that are new since the last time.
    private func snapshots() throws -> [String: Saved] {
        var result: [String: Saved] = [:]
        for id in try FileManager.default.contentsOfDirectory(
            atPath: scratch.path(of: "repo/snapshots"))
        where id.count == 64 {
            if let known = saved[id] {
                result[id] = known
                continue
            }
            let (code, lines) = try run(["cat", "snapshot", id, "--no-lock"])
            try require(code == 0, "the new snapshot \(id) cannot be read: \(lines)")
            let json = try JSONSerialization.jsonObject(with: Data(lines.joined().utf8))
            guard let entry = json as? [String: Any], let time = entry["time"] as? String,
                let date = try? Date(time, strategy: .iso8601)
            else { throw Violation("unexpected snapshot: \(lines)") }
            result[id] = Saved(
                time: date, tags: Set(entry["tags"] as? [String] ?? []),
                original: entry["original"] as? String)
        }
        return result
    }

    private func verify(
        _ status: Status, _ calls: [Call], time: Date, problem: String?, hasLittleSpace: Bool
    ) throws {
        count("backups")
        if calls.contains(where: { $0.command == "prune" }) { try giveUpDamagedFile() }
        let before = saved
        var now = try snapshots()
        // Moved away by us. It can still come back.
        if case .missing(let file) = damage,
            let id = file.split(separator: "/").last.map(String.init)
        {
            now[id] = before[id]
        }
        saved = now

        // 1. The only thing that removes backups, and what has to come before it.
        let removed = before.filter { now[$0.key] == nil && !$0.value.isCopyOfParent }
        let removal = calls.firstIndex { $0.removesBackups }
        try require(calls.count { $0.removesBackups } <= 1, "removed twice")
        if let removal {
            let checks = calls[..<removal].indices.filter { calls[$0].command == "check" }
            guard let check = checks.last, checks.allSatisfy({ calls[$0].exitCode == 0 }) else {
                throw Violation("removed without a clean check")
            }
            let between = calls[(check + 1)..<removal].map(\.command)
            try require(
                between.allSatisfy { ["snapshots", "forget"].contains($0) },
                "not right before: \(between)")
            let later = before.values.filter { !$0.isCopyOfParent && $0.time > time }
            try require(later.isEmpty, "removed although the clock is wrong")
        } else {
            try require(removed.isEmpty, "removed without the tidy-up: \(removed)")
        }
        for snapshot in removed.values {
            try require(snapshot.tags.contains("finished"), "removed without a label: \(snapshot)")
        }
        count("removed backups", removed.count)

        // 2. The new backup is there, and says what it is.
        let new = now.filter { before[$0.key] == nil && !$0.value.isCopyOfParent }
        try verifyNew(new, status, time: time, problem: problem, hasLittleSpace: hasLittleSpace)

        // 3. What is promised for each label is still there.
        for snapshot in new.values where snapshot.tags.contains("finished") {
            everSaved[snapshot.label, default: []].insert(snapshot.time)
        }
        for (label, times) in everSaved {
            let present = Set(now.values.filter { $0.label == label }.map(\.time))
            let missing = BackupJobTests.kept(of: Array(times)).subtracting(present).subtracting(
                gone)
            try require(missing.isEmpty, "promised but not there: \(label) \(missing)")
        }

        // 4. If the tidy-up went well, everything else is gone.
        if let removal, calls[removal].exitCode == 0 {
            let labels = Dictionary(grouping: Array(now.values) + removed.values, by: \.label)
            for (label, snapshots) in labels
            where label.contains("finished") && !label.contains("rewrite") {
                let left = Set(now.values.filter { $0.label == label }.map(\.time))
                let expected = BackupJobTests.kept(of: snapshots.map(\.time))
                try require(left == expected, "\(label): \(left) instead of \(expected)")
            }
            try require(
                !now.values.contains {
                    $0.isCopyOfParent && $0.original.map { before[$0] != nil } == true
                },
                "a copy of a parent is left")
            if calls.contains(where: { $0.command == "prune" && $0.exitCode == 0 }) {
                count("tidy-ups")
                lastTidyUp = realTime
            }
        }
        let isTrouble =
            damage != nil || problem != nil || clockError != 0 || status.damage != nil
            || status.tidyUpProblem != nil || new.isEmpty
        // A tidy-up that was planned with a wrong clock can be late, but at most a week from the first backup
        // with the right one.
        calmSince = isTrouble ? nil : calmSince ?? realTime
        let week = 7.0 * 24 * 3600
        if let calmSince, realTime.timeIntervalSince(calmSince) > week {
            let isRecent = lastTidyUp.map { realTime.timeIntervalSince($0) < week } ?? false
            try require(isRecent, "no tidy-up for more than a week: \(status)")
        }

        // 5. Everything that is left can be read.
        if damage == nil {
            let (code, lines) = try run(["check", "--read-data", "--no-lock"])
            try require(code == 0, "the repository is damaged: \(lines.suffix(10))")
            for id in [new.keys.first, pick(now.keys.sorted())].compactMap({ $0 }) {
                try verifyContents(id)
            }
        }
    }

    /// If restic has removed old data without the damaged file, nothing needs it, and it must not come back.
    private func giveUpDamagedFile() throws {
        switch damage {
        case .missing(let file):
            log.append("  \(file) is not needed any more")
            try FileManager.default.removeItem(atPath: scratch.path(of: "away"))
            if let id = file.split(separator: "/").last.map(String.init) { forgetAbout([id]) }
        case .changed(let file, _) where !exists(file): break
        case .changed, nil: return
        }
        damage = nil
    }

    private func verifyNew(
        _ new: [String: Saved], _ status: Status, time: Date, problem: String?, hasLittleSpace: Bool
    ) throws {
        guard let outcome = status.lastAttempt?.outcome else { throw Violation("no attempt") }
        let number = problem == "crash while labelling" ? 2 : 1
        switch outcome {
        case .waitingForDisk:
            throw Violation("waiting for a disk that is there")
        case .failed(let reason):
            count("failed backups")
            try require(problem == "killed backup" || damage != nil, "failed: \(reason)")
            try require(
                new.isEmpty || problem == "killed backup", "failed, but there is a snapshot")
            return
        case .complete, .incomplete:
            try require(
                new.count == number && new.values.allSatisfy { $0.time == time },
                "expected a new snapshot of \(time): \(new)")
        }
        var expected = files
        if !isDiskConnected { expected = expected.filter { !$0.key.hasPrefix("disk/") } }
        contents[time] = expected
        guard damage == nil, let id = new.keys.first else { return }

        // What is really missing from it, and why.
        let found = try restore(id)
        var causes: Set<String> = isDiskConnected ? [] : ["disk"]
        for (path, text) in expected where found[path] != text {
            if let cause = locked.first(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                causes.insert(cause)
            } else {
                try require(
                    hasLittleSpace && iCloudFiles.contains(path), "\(path) is missing or old")
                causes.insert(path)
            }
        }
        // An unchanged file can be in the backup although restic cannot open it any more.
        for path in locked where expected[path] != nil && found[path] == expected[path] {
            causes.insert(path + " lacks details")
        }
        // Without its contents, nobody can say whether there are any.
        causes.formUnion(locked.filter { $0 == "source/folder0" })
        for (path, text) in found where expected[path] != text {
            throw Violation("\(path) has other contents: \(text)")
        }
        if case .complete = outcome {
            try require(causes.isEmpty, "called complete, but \(causes) is missing")
        } else {
            try require(!causes.isEmpty || status.damage != nil, "called incomplete for no reason")
        }
        for snapshot in new.values where snapshot.tags.contains("finished") {
            let label = snapshot.label
            try require(
                snapshot.tags.contains("complete") == causes.isEmpty,
                "\(label), but missing: \(causes)")
            // The same label for the same gap, and only for that.
            try require(
                gapOfLabel[label, default: causes] == causes,
                "\(label) for \(causes) and for \(gapOfLabel[label] ?? [])")
            gapOfLabel[label] = causes
            // Two if a disk was unplugged after the scan and had files on it that were too large.
            try require(gapOfLabel.count { $0.value == causes } <= 2, "many labels for \(causes)")
        }
        if problem == nil {
            try require(
                new.values.allSatisfy { $0.tags.contains("finished") }, "not labelled: \(new)")
        }
        count(causes.isEmpty ? "complete backups" : "incomplete backups")
    }

    private func restore(_ id: String) throws -> [String: String] {
        let target = "restored"
        defer { try? FileManager.default.removeItem(atPath: scratch.path(of: target)) }
        let (code, lines) = try run([
            "restore", id, "--no-lock", "--target", scratch.path(of: target),
        ])
        try runForDestinationTest(
            "/bin/chmod", ["-R", "u+rwX", scratch.path(of: target)], in: scratch.url)
        try require(code == 0, "\(id) cannot be restored: \(lines.suffix(10))")
        let root = scratch.path(of: target) + scratch.url.path
        var result: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root) {
            var isFolder: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: root + "/" + path, isDirectory: &isFolder)
            if !isFolder.boolValue {
                result[path] = try String(contentsOfFile: root + "/" + path, encoding: .utf8)
            }
        }
        return result
    }

    /// Compares a backup with the files as they were then. Any may be missing, but none may differ.
    private func verifyContents(_ id: String) throws {
        guard let snapshot = saved[id], !snapshot.isCopyOfParent else { return }
        let found = try restore(id)
        guard let expected = contents[snapshot.time] else { return }
        for (path, text) in found {
            try require(expected[path] == text, "\(path) in \(id) has the contents \(text)")
        }
        if snapshot.tags.contains("complete") {
            try require(found == expected, "\(id) is not complete any more")
        }
    }

    func checkEverything() throws {
        if let damage { try repair(damage) }
        for id in saved.keys.sorted() { try verifyContents(id) }
        count("kept backups", saved.count)
    }
}

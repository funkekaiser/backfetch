import BackfetchCore
import BackfetchTestSupport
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
        // Short histories never have more than the 30 days that always stay.
        if steps >= 100 { #expect(total["removed for space", default: 0] > 0) }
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

/// A made-up backup disk with the real repository on it.
private final class MadeUpDisk: Sendable {
    static let size: Int64 = 1_000_000
    /// 2%.
    static let margin = size / 50

    struct State {
        /// Everything on it except the repository.
        var otherFiles: Int64 = 0
        /// If something holds on to all that was ever stored, as a snapshot of the disk does, the most that
        /// was seen so far.
        var held: Int64?
    }

    let state = Mutex(State())
    private let repository: String

    init(repository: String) { self.repository = repository }

    var isHeld: Bool { state.withLock { $0.held != nil } }

    var free: Int64 {
        var used: Int64 = 0
        for folder in ["data", "index", "snapshots"] {
            let path = repository + "/" + folder
            // restic may just be removing one of them.
            for file in (try? FileManager.default.subpathsOfDirectory(atPath: path)) ?? [] {
                var info = stat()
                if lstat(path + "/" + file, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
                    used += Int64(info.st_size)
                }
            }
        }
        return state.withLock { state in
            if let held = state.held { state.held = max(held, used) }
            return max(0, Self.size - state.otherFiles - max(used, state.held ?? 0))
        }
    }
}

private final class RandomHistory {
    private struct Saved {
        var time: Date
        var tags: Set<String>
        var original: String?
        var isCopyOfParent: Bool {
            tags.contains("rewrite") && time.timeIntervalSince1970 == 946_684_800
        }
        var hasLabel: Bool { !tags.isDisjoint(with: ["complete", "incomplete"]) }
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
        /// "forget" with rules, not with IDs.
        var thinsOut: Bool { command == "forget" && arguments.contains("--keep-") }
        var ids: Set<String> {
            Set(arguments.split(separator: " ").map(String.init).filter { $0.count == 64 })
        }
    }

    private(set) var log: [String] = []
    private(set) var counts: [String: Int] = [:]

    private let scratch: Scratch
    private let settings: SavedSettings
    private let id = UUID()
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
    private let disk: MadeUpDisk
    private var isNearlyFull = false
    private var limit: Int64?
    /// Until then, there may be no other clean-up, because removing for space did not help the last time.
    private var pauseEnd: Date?

    // What is in the repository.
    private var saved: [String: Saved] = [:]
    /// The files as they were at the time of each backup.
    private var contents: [Date: [String: String]] = [:]
    /// All backups there ever were, by label.
    private var everSaved: [String: Set<Date>] = [:]
    /// Lost through damage, or removed by the user of this story.
    private var gone: Set<Date> = []
    private var lastTidyUp: Date?
    /// The first backup since the last trouble, or nil while there is some.
    private var calmSince: Date? = .distantPast
    private var lastProblem: String?

    init(seed: UInt64) throws {
        random = SeededGenerator(state: seed)
        scratch = try Scratch()
        disk = MadeUpDisk(repository: scratch.path(of: "repo"))
        settings = SavedSettings(
            root: try JSONStore(folder: scratch.url.appending(path: "Application Support")))
        store = try settings.createStore(of: id)
        try scratch.createQuickRepository()
        restic = scratch.restic()
        let secrets = InMemorySecretStore()
        try secrets.add("test-password", for: SecretName.recoveryKey)
        let installation = Installation(
            root: settings.root, secrets: secrets,
            // Every call leaves a line. "control" is what goes wrong this time.
            restic: try scratch.fakeRestic(
                """
                for argument in "$@"; do case "$argument" in
                  backup|cat|check|forget|list|ls|prune|rewrite|snapshots|stats|tag|unlock) command=$argument; break ;;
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
        job = BackupJob(installation: installation, id: id)
        job.iCloud = .standIn
        job.eviction = .standIn()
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
        try settings.save(
            only: Configuration(
                destination: destination,
                repositoryID: try Repository(restic: restic).open(), host: try ThisMac.id(),
                sources: ["source", "disk"].map { scratch.path(of: $0) }, exclusions: []),
            id: id)
    }

    // MARK: - One step

    func step() throws {
        try changeFiles()
        try changeClock()
        try changeRepository()
        changeDisk()
        let time = Date(
            timeIntervalSince1970: (realTime + clockError).timeIntervalSince1970.rounded(.down))
        job.now = { time }
        let hasLittleSpace = chance(0.05)
        job.freeSpace = { DownloadPlan.floor + (hasLittleSpace ? 20 : 100_000_000_000) }
        job.diskSpace = { [disk] path in
            // The other one is the Mac's.
            guard path.hasSuffix("/repo") else { return .init(free: .max, size: .max) }
            return .init(free: disk.free, size: MadeUpDisk.size)
        }
        try changeLimit()
        // It can also get there while the backup runs.
        isNearlyFull = disk.free < 2 * MadeUpDisk.margin

        let problem = try chooseProblem()
        let marker = scratch.path(of: "waiting")
        let statusBefore = try? Data(contentsOf: store.folder.appending(path: FileName.status))
        try? FileManager.default.removeItem(atPath: scratch.path(of: "calls"))
        log.append(
            "\(time.formatted(.iso8601)) error \(Int(clockError)) problem: \(problem ?? "none") "
                + "locked: \(locked.sorted()) disk: \(isDiskConnected) space: \(!hasLittleSpace) "
                + "damage: \(damage.map { "\($0.file)" } ?? "none") "
                + "backup disk: \(disk.free) held: \(disk.isHeld) limit: \(limit ?? 0)")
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
        try verify(
            status, calls, time: time, problem: problem,
            hasLittleSpace: hasLittleSpace)
        if let statusBefore, chance(0.03) {
            // As if Backfetch had crashed before it saved anything.
            log.append("  the status is lost")
            try statusBefore.write(to: store.folder.appending(path: FileName.status))
            pauseEnd = nil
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
            (pick([0.1, 0.1, 0.2, 0.5, 1, 2, 5, 24, 24, 24, 72, 8 * 24, 31 * 24]) ?? 1) * hour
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

    /// Somebody saves other files on the backup disk, or deletes them again.
    private func changeDisk() {
        let (fills, empties, holds) = (chance(0.06), chance(0.2), chance(0.3))
        let left = Int64.random(in: 0..<2 * MadeUpDisk.margin, using: &random)
        let free = disk.free
        disk.state.withLock { disk in
            if disk.otherFiles > 0, empties {
                disk.otherFiles = 0
                disk.held = nil
            } else if disk.otherFiles == 0, fills {
                disk.otherFiles = max(0, free - left)
                if holds { disk.held = 0 }
            }
        }
    }

    /// Somebody sets a size limit close to what the backups take now, or removes it again.
    private func changeLimit() throws {
        let old = limit
        if limit != nil {
            if chance(0.1) { limit = nil }
        } else if damage == nil, chance(0.1) {
            limit = max(1, try size() + Int64.random(in: -3000..<1000, using: &random))
        }
        guard limit != old else { return }
        var configuration = try settings.configuration(of: id)
        configuration.sizeLimit = limit
        try settings.save(only: configuration, id: id)
    }

    /// What the data of all backups takes.
    private func size() throws -> Int64 {
        let (code, lines) = try run(["stats", "--json", "--mode", "raw-data", "--no-lock"])
        let json = try JSONSerialization.jsonObject(with: Data((lines.last ?? "").utf8))
        guard code == 0, let size = (json as? [String: Any])?["total_size"] as? Int64 else {
            throw Violation("no size: \(lines)")
        }
        return size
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
            "damage that the next check does not find": """
            if [ $command = check ]; then
              printf '%s\n' '{"message_type":"exit_error","code":1,"message":"Fatal: repository contains errors"}'
              note 1
            fi
            """,
            "copy of the parent stays":
                "[ $command != forget ] || case \"$*\" in *--keep-*) ;; *) note 1; esac",
            "killed forget": killed("forget"),
            "killed prune": killed("prune"),
            "killed backup": killed("backup"),
            // restic ends by itself then and leaves no lock.
            "full disk": """
            if [ $command = backup ]; then
              after=0.1; run_and_kill "$@"; rm -f '\(scratch.path(of: "repo/locks"))'/*
              echo '{"message_type":"exit_error","code":1,"message":"Fatal: no space left on device"}'
              note 1
            fi
            """,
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
        // With 1, restic has removed nothing, because it noticed that something is missing.
        if calls.contains(where: { $0.command == "prune" && $0.exitCode != 1 }) {
            try giveUpDamagedFile()
        }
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
        let removal = calls.firstIndex { $0.thinsOut }
        try require(calls.count { $0.thinsOut } <= 1, "removed twice")
        let removedForSpace = try verifyMakingRoom(
            status, calls, before: before, removed: removed, time: time, problem: problem)
        if let removal {
            let checks = calls[..<removal].indices.filter { calls[$0].command == "check" }
            guard let check = checks.last, checks.allSatisfy({ calls[$0].exitCode == 0 }) else {
                throw Violation("removed without a clean check")
            }
            let between = calls[(check + 1)..<removal].map(\.command)
            try require(
                between.allSatisfy { ["snapshots", "forget", "stats"].contains($0) },
                "not right before: \(between)")
            let later = before.values.filter { !$0.isCopyOfParent && $0.time > time }
            try require(later.isEmpty, "removed although the clock is wrong")
        } else {
            try require(removed.isEmpty, "removed without the tidy-up: \(removed)")
        }
        for snapshot in removed.values {
            try require(snapshot.hasLabel, "removed without a label: \(snapshot)")
        }
        count("removed backups", removed.count)

        // 2. The new backup is there, and says what it is.
        let new = now.filter { before[$0.key] == nil && !$0.value.isCopyOfParent }
        try verifyNew(new, status, time: time, problem: problem, hasLittleSpace: hasLittleSpace)

        // 3. What is promised for each label is still there.
        for snapshot in new.values where snapshot.hasLabel {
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
            let labelled = (Array(now.values) + removed.values).filter {
                $0.hasLabel && !$0.isCopyOfParent
            }
            for (label, snapshots) in Dictionary(grouping: labelled, by: \.label) {
                let left = Set(now.values.filter { $0.label == label }.map(\.time))
                let expected = BackupJobTests.kept(of: snapshots.map(\.time))
                    .subtracting(removedForSpace)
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

    /// The second removal: only if space runs out, only what may go, the oldest first, and never for nothing.
    /// Returns the times of what it removed.
    private func verifyMakingRoom(
        _ status: Status, _ calls: [Call], before: [String: Saved], removed: [String: Saved],
        time: Date, problem: String?
    ) throws -> Set<Date> {
        let backups = before.filter { !$0.value.isCopyOfParent }
        let removals = calls.indices.filter {
            calls[$0].command == "forget" && !calls[$0].ids.isDisjoint(with: backups.keys)
        }
        let didNotAppear = RepositoryError.spaceDidNotAppear.description
        if status.tidyUpProblem == RepositoryError.tooLittleSpace.description,
            calls.contains(where: \.thinsOut)
        {
            count("too little space")
        }
        let isFailed =
            switch status.lastAttempt?.outcome {
            case .failed, .stopped: true
            case .complete, .incomplete, .waitingForDisk, .waitingForWiFi, nil: false
            }
        // A sign of damage brings the next turn forward, and so does a clock that jumps back.
        if problem != nil || damage != nil || status.damage != nil { pauseEnd = nil }
        if calls.contains(where: { $0.command == "check" }) {
            try require(
                pauseEnd.map { time >= $0 || $0 > time + 7 * 24 * 3600 } ?? true,
                "tried again although it did not help")
            pauseEnd = nil
        }
        guard let index = removals.first else {
            if let limit, damage == nil, problem == nil, !isFailed, status.damage == nil,
                status.tidyUpProblem == nil
            {
                try require(try size() <= limit, "over the limit, and nothing happens")
            }
            return []
        }
        let removal = calls[index]
        try require(removals.count == 1, "removed twice for space")
        try require(isFailed || limit != nil, "removed for space without a need")
        // The rest of what comes before it is verified with the first removal.
        guard let first = calls.firstIndex(where: { $0.thinsOut }), first < index else {
            throw Violation("removed for space without thinning out")
        }
        try require(
            calls[first..<index].allSatisfy {
                ["snapshots", "forget", "prune", "stats"].contains($0.command) && $0.exitCode == 0
            }, "removed for space after a problem")

        func day(_ backup: Saved) -> Int { Int(backup.time.timeIntervalSince1970) / 86400 }
        // The new one counts as well, but is never one of those that may go.
        let labelled = backups.merging(saved) { old, _ in old }
            .filter { !$0.value.isCopyOfParent && $0.value.hasLabel }
        let recentDays = Set(labelled.values.map(day)).sorted().suffix(30)
        let newestComplete = labelled.values.filter { $0.tags.contains("complete") }
            .map(\.time).max()
        guard let newestComplete else { throw Violation("removed without a complete backup") }
        let removable = labelled.filter {
            !recentDays.contains(day($0.value)) && $0.value.time != newestComplete
        }
        try require(
            removal.ids.isSubset(of: removable.keys), "removed one that is protected: \(removal)")
        // Fewer if it was killed.
        let times = Set(removal.ids.compactMap { removed[$0]?.time })
        gone.formUnion(times)
        guard removal.exitCode == 0 else { return times }

        try require(removal.ids.isSubset(of: removed.keys), "not removed: \(removal)")
        let older = removable.filter {
            removed[$0.key] == nil && $0.value.time < (times.max() ?? time)
        }
        try require(older.isEmpty, "an older one is still there: \(older)")
        count("removed for space", times.count)
        if let limit, !isFailed {
            count("removed for the limit", times.count)
            if status.tidyUpProblem == nil, calls.last?.exitCode == 0 {
                try require(try size() <= limit - limit / 50, "removed too few for the limit")
            }
        } else if status.tidyUpProblem == didNotAppear {
            // All data is in a few files here, and the free space can be too small to write one of them again.
            let largest = try scratch.dataFiles().values.max() ?? 0
            try require(disk.isHeld || Int64(largest) > disk.free / 2, "the space is there")
            count("space did not appear")
            pauseEnd = time + 7 * 24 * 3600
        } else if calls.last?.command == "prune", calls.last?.exitCode == 0 {
            // At least half of 2%, because half of what was missing is enough.
            try require(disk.free >= MadeUpDisk.margin, "removed for nothing: \(disk.free)")
        }
        return times
    }

    /// If restic has removed old data without the damaged file, nothing needs it, and it must not come back.
    private func giveUpDamagedFile() throws {
        switch damage {
        case .missing(let file):
            // One that was killed may not have come that far.
            let name = file.split(separator: "/").last ?? ""
            let (_, lines) = try run(["check", "--no-lock"])
            if lines.contains(where: { $0.contains("pack \(name): does not exist") }) { return }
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
        case .waitingForDisk, .waitingForWiFi:
            throw Violation("waiting for a disk that is there")
        case .failed, .stopped:
            count("failed backups")
            let isExpected =
                isNearlyFull || ["killed backup", "full disk"].contains(problem)
            try require(isExpected || damage != nil, "\(outcome)")
            try require(new.isEmpty || isExpected, "failed, but there is a snapshot")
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
        for snapshot in new.values where snapshot.hasLabel {
            try require(
                snapshot.tags == ["backfetch", causes.isEmpty ? "complete" : "incomplete"],
                "\(snapshot.label), but missing: \(causes)")
        }
        if problem == nil {
            try require(new.values.allSatisfy(\.hasLabel), "not labelled: \(new)")
        }
        count(causes.isEmpty ? "complete backups" : "incomplete backups")
    }

    private func restore(_ id: String) throws -> [String: String] {
        let target = "restored"
        defer { try? FileManager.default.removeItem(atPath: scratch.path(of: target)) }
        let (code, lines) = try run([
            "restore", id, "--no-lock", "--target", scratch.path(of: target),
        ])
        try runProgram(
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

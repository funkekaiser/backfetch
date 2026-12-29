import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Backups of the same files to two places. What happens in one must never matter for the other.
@Suite(.ownThreads)
struct TwoPlacesTests {
    private let test: BackupJobTests
    private var scratch: Scratch { test.scratch }
    private let first: Repository
    private let second: Repository
    private let secondStore: JSONStore

    init() throws {
        test = try BackupJobTests()
        first = try test.setUp()
        secondStore = try JSONStore(folder: test.store.folder.appending(path: "second"))
        let folder = test.scratch.url.appending(path: "repo 2")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var restic = test.scratch.restic()
        restic.repository = folder.path
        second = Repository(restic: restic)
        try test.secrets.entries(of: .second).add("test-password", for: SecretName.recoveryKey)
        try secondStore.write(
            Configuration(
                destination: .folder(try Volumes.destination(for: folder)),
                repositoryID: try second.create(), host: try ThisMac.id(), sources: [],
                exclusions: []), to: FileName.config)
    }

    private func job(_ place: Place) -> BackupJob {
        var job = test.job
        job.place = place
        job.store = place == .first ? test.store : secondStore
        job.secrets = test.secrets.entries(of: place)
        return job
    }

    private func change(_ place: Place, _ change: (inout Configuration) throws -> Void) throws {
        let store = job(place).store
        var settings = try #require(try store.read(Configuration.self, from: FileName.config))
        try change(&settings)
        try store.write(settings, to: FileName.config)
    }

    private let complete = Status.Outcome.complete(vanished: [])

    /// Restores the newest backup and compares it with the files on the Mac.
    private func expectNewestIsWhole(_ repository: Repository, _ name: String) throws {
        let newest = try #require(try repository.snapshots().max { $0.time < $1.time })
        #expect(newest.isComplete)
        let target = scratch.url.appending(path: "restored \(name)")
        #expect(try repository.restore([test.source], from: newest.id, into: target) == .complete)
        #expect(
            FileManager.default.contentsEqual(
                atPath: test.source, andPath: target.path + test.source))
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
    }

    @Test func eachPlaceGetsEveryChange() throws {
        for place in Place.allCases {
            #expect(try job(place).run().lastAttempt?.outcome == complete)
        }
        try scratch.write("two, and longer", to: "source/one.txt")
        try scratch.write("new", to: "source/new.txt")
        for place in Place.allCases {
            #expect(try job(place).run().lastAttempt?.outcome == complete)
        }
        try expectNewestIsWhole(first, "1")
        try expectNewestIsWhole(second, "2")
        #expect(try first.snapshots().count == 2 && second.snapshots().count == 2)
    }

    /// After sleep, both jobs start in the same moment.
    @Test func bothAtOnceAreBothWhole() async throws {
        try scratch.writeRandomFile("source/large", megabytes: 100)
        for number in 0..<300 { try scratch.write("\(number)", to: "source/many/\(number)") }
        for round in 1...2 {
            try scratch.write("round \(round)", to: "source/one.txt")
            async let one = onOwnThread { [job = job(.first)] _ in try job.run() }
            async let two = onOwnThread { [job = job(.second)] _ in try job.run() }
            #expect(try await one.lastAttempt?.outcome == complete)
            #expect(try await two.lastAttempt?.outcome == complete)
        }
        try expectNewestIsWhole(first, "1")
        try expectNewestIsWhole(second, "2")
    }

    /// The other one still thins out its old backups, too.
    @Test(arguments: Place.allCases)
    func damageInOnePlaceIsOnlyThere(damaged: Place) throws {
        let hour = Date(timeIntervalSince1970: 4_102_444_800)
        for place in Place.allCases {
            var job = job(place)
            try job.store.write(Status(), to: FileName.status)
            for minute in 0..<3 {
                job.now = { hour + Double(minute) * 60 }
                #expect(try job.run().lastAttempt?.outcome == complete)
            }
        }
        #expect(try first.snapshots().count == 3 && second.snapshots().count == 3)
        let folder = scratch.url.appending(path: damaged == .first ? "repo" : "repo 2")
        let data = folder.appending(path: "data")
        for path in try FileManager.default.subpathsOfDirectory(atPath: data.path)
        where path.count > 64 {
            try FileManager.default.removeItem(at: data.appending(path: path))
        }
        for place in Place.allCases {
            var job = job(place)
            var status = try #require(try job.store.read(Status.self, from: FileName.status))
            status.planTidyUp(now: hour - 8 * 24 * 60 * 60, inDays: 7)
            try job.store.write(status, to: FileName.status)
            let repository = place == .first ? first : second
            let before = try repository.snapshots().count
            job.now = { hour + 600 }
            let result = try job.run()
            #expect((result.damage != nil) == (place == damaged))
            if place == damaged {
                #expect(result.lastAttempt?.outcome != complete)
                #expect(try repository.snapshots().count == before + 1)
            } else {
                #expect(result.lastAttempt?.outcome == complete)
                #expect(try repository.snapshots().count < before)
            }
        }
    }

    @Test func aSizeLimitCountsForItsPlaceOnly() throws {
        let start = Date(timeIntervalSince1970: 4_102_444_800)
        for repository in [first, second] {
            for day in (1...33).reversed() {
                if day > 31 { try scratch.writeRandomFile("source/big", megabytes: 3) }
                if day == 31 {
                    try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
                }
                let time = start - Double(day) * 24 * 60 * 60
                let arguments = ResticArguments.backup(
                    sources: [test.source], host: try ThisMac.id(), time: time, parent: .nothing,
                    exclusions: ["--tag", "complete"], ignoreCtime: false)
                var restic = repository.restic
                restic.environment = ["TZ": "UTC"]
                #expect(try restic.run(arguments, onLine: { _ in }).code == 0)
            }
        }
        try change(.first) { $0.sizeLimit = 4_000_000 }
        for place in [Place.second, .first, .second] {
            var job = job(place)
            var status = try job.store.read(Status.self, from: FileName.status) ?? Status()
            status.planTidyUp(now: start, inDays: 7)
            try job.store.write(status, to: FileName.status)
            job.now = { start }
            #expect(try job.run().lastAttempt?.outcome == complete)
        }
        #expect(try first.snapshots().count < 34)
        #expect(try first.size(of: first.snapshots()) < 4_000_000)
        #expect(try second.snapshots().count == 35)
        #expect(try second.size(of: second.snapshots()) > 6_000_000)
    }

    @Test func aDiskThatIsAwayHoldsUpOnlyItsPlace() throws {
        for away in Place.allCases {
            let settings = try job(away).store.read(Configuration.self, from: FileName.config)
            try change(away) {
                $0.destination = .folder(try .init(volume: UUID(), path: "repo"))
            }
            #expect(try job(away).run().lastAttempt?.outcome == .waitingForDisk)
            #expect(try job(away.other).run().lastAttempt?.outcome == complete)
            try job(away).store.write(settings, to: FileName.config)
        }
    }

    /// Nobody knows what to back up then, and an empty backup must not look like a good one.
    @Test(arguments: ["damaged", nil])
    func withoutTheSettingsOfTheFirstPlaceNothingIsBackedUp(content: String?) throws {
        let file = test.store.folder.appending(path: FileName.config)
        try FileManager.default.removeItem(at: file)
        if let content { try Data(content.utf8).write(to: file) }
        #expect(throws: DamagedSettings()) { try job(.second).run() }
        #expect(try second.snapshots().isEmpty)
    }

    @Test func whatIsLeftOutAndTurnedOffCountsForBoth() throws {
        try scratch.write("x", to: "source/movies/a")
        try change(.first) {
            $0.exclusions = [try #require(Exclusion(rawValue: test.source + "/movies"))]
        }
        #expect(try job(.second).run().lastAttempt?.outcome == complete)
        let id = try #require(try second.snapshots().first).id
        #expect(try second.files(in: id, folder: test.source).map(\.path).count == 1)
        try change(.first) { $0.isTurnedOff = true }
        #expect(throws: TurnedOff.self) { try job(.second).run() }
        // Copied to another Mac together with those of the first place.
        for place in Place.allCases { try change(place) { $0.host = "another Mac" } }
        #expect(
            try job(.second).run().lastAttempt?.outcome
                == .failed(reason: SettingsFromElsewhere().description))
        #expect(try second.snapshots().count == 1)
    }

    /// Downloads for one backup would fit, but not for two at the same time.
    @Test func eachBackupDownloadsIntoHalfOfTheSpace() throws {
        try scratch.createICloudOnlyFile("source/large")
        #expect(truncate(scratch.path(of: "source/large"), 300) == 0)
        for place in Place.allCases {
            var job = job(place)
            job.iCloud = .standIn
            job.eviction.system = .standIn
            job.eviction.evict = { _ in }
            job.freeSpace = { DownloadPlan.floor + 500 }
            guard case .incomplete(let missed) = try job.run().lastAttempt?.outcome else {
                Issue.record("expected incomplete")
                continue
            }
            #expect(missed.map(\.path) == [scratch.path(of: "source/large")])
            #expect(missed.first?.reason.contains("With two backup places") == true)
        }
    }

    /// Settings from another Mac come along when moving to a new one.
    @Test(arguments: ["another Mac", nil])
    func aloneABackupDownloadsIntoAllOfTheSpace(hostOfSecond: String?) throws {
        try scratch.createICloudOnlyFile("source/large")
        #expect(truncate(scratch.path(of: "source/large"), 300) == 0)
        if let hostOfSecond {
            try change(.second) { $0.host = hostOfSecond }
        } else {
            try secondStore.remove(FileName.config)
        }
        var job = job(.first)
        job.iCloud = .standIn
        job.eviction.system = .standIn
        job.eviction.evict = { _ in }
        job.freeSpace = { DownloadPlan.floor + 500 }
        #expect(try job.run().lastAttempt?.outcome == complete)
    }
}

/// Setting up the second place next to the first one.
@Suite(.ownThreads)
struct SecondPlaceSetupTests {
    private let fixture: SetupFixture
    private var scratch: Scratch { fixture.scratch }
    private var otherDisk: URL { scratch.url.appending(path: "other disk") }

    init() throws { fixture = try SetupFixture() }

    private func settings(_ place: Place) throws -> Configuration? {
        try fixture.setup(place).finishedSettings()
    }

    private func key(_ place: Place) throws -> String? {
        try fixture.secrets.entries(of: place).secret(for: SecretName.recoveryKey)
    }

    private var secondFolder: URL { fixture.store.folder.appending(path: "second") }

    private func fileOfFirst() throws -> Data {
        try Data(contentsOf: fixture.store.folder.appending(path: FileName.config))
    }

    @Test func theFirstPlaceStaysAsItIs() async throws {
        try await fixture.finish()
        #expect(!FileManager.default.fileExists(atPath: secondFolder.path))
        #expect(try settings(.second) == nil)
        let before = try fileOfFirst()
        let disk = try fixture.diskContents()

        try await fixture.finish(.second, on: otherDisk)
        #expect(try fileOfFirst() == before)
        #expect(try fixture.diskContents() == disk)
        // The same key, as an entry of its own.
        #expect(try key(.second) != nil && key(.second) == key(.first))
        let (first, second) = try (#require(try settings(.first)), #require(try settings(.second)))
        #expect(first.repositoryID != second.repositoryID)
        #expect(first.selection == second.selection && second.placeName != nil)
        // No copy that could become different.
        let file = try #require(
            try JSONStore(folder: secondFolder).read(Configuration.self, from: FileName.config))
        #expect(file.selection == nil && file.sources.isEmpty && file.exclusions.isEmpty)
        #expect(throws: InvalidConfiguration.self) { try file.validate() }

        // Another place for the first one is no reason to forget the second, and the other way round.
        try await fixture.finish(on: scratch.url.appending(path: "third"))
        #expect(try settings(.second) == second)
        let moved = try fileOfFirst()
        try await fixture.finish(.second, on: scratch.url.appending(path: "fourth"))
        #expect(try fileOfFirst() == moved)
        #expect(try settings(.second)?.repositoryID != second.repositoryID)
    }

    @Test func itNeedsAFirstPlaceThatIsTurnedOn() async throws {
        await #expect(throws: NotSetUp.self) { try await fixture.finish(.second, on: otherDisk) }
        #expect(try key(.second) == nil && key(.first) == nil)
        try await fixture.finish()
        var first = try #require(try fixture.settings())
        first.isTurnedOff = true
        try fixture.store.write(first, to: FileName.config)
        await #expect(throws: TurnedOff.self) { try await fixture.finish(.second, on: otherDisk) }
        try Data("damaged".utf8).write(
            to: fixture.store.folder.appending(path: FileName.config))
        await #expect(throws: DamagedSettings()) {
            try await fixture.finish(.second, on: otherDisk)
        }
        #expect(!FileManager.default.fileExists(atPath: otherDisk.path))
    }

    /// Until its first backup is finished, it is as empty as that of a setup that was broken off, and it opens with
    /// the same key.
    @Test func theEmptyRepositoryOfTheOtherPlaceIsRefused() async throws {
        try await fixture.finish()
        await #expect(throws: RepositoryError.alreadyExists) {
            try await fixture.setup(.second).prepare(.folder(fixture.disk))
        }
        try await fixture.finish(.second, on: otherDisk)
        await #expect(throws: RepositoryError.alreadyExists) {
            try await fixture.setup().prepare(.folder(otherDisk))
        }
        // Not if it was only begun.
        let third = scratch.url.appending(path: "third")
        try await fixture.setup(.second).prepare(.folder(third))
        try await fixture.setup(.second).prepare(.folder(third))
    }

    /// Both setups are open at the same time, and neither has saved anything yet.
    @Test func twoSetupsCannotFinishWithTheSamePlace() async throws {
        try await fixture.finish()
        let (first, second) = (fixture.setup(), fixture.setup(.second))
        try await first.prepare(.folder(otherDisk))
        try await second.prepare(.folder(otherDisk))
        try await second.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        let before = try fileOfFirst()
        await #expect(throws: RepositoryError.alreadyExists) {
            try await first.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        #expect(try fileOfFirst() == before)
    }

    @Test func theDiskOfTheOtherPlaceIsRefused() async throws {
        let disks = try ["USB 1", "USB 2"].map {
            try MemoryDisk(at: scratch.url.appending(path: $0))
        }
        func prepare(_ place: Place, _ folder: String) async throws -> Setup {
            let setup = fixture.setup(place, allowsAnyDisk: false)
            try await setup.prepare(.folder(scratch.url.appending(path: folder)))
            return setup
        }
        func finish(_ setup: Setup) async throws {
            try await setup.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        try await finish(prepare(.first, "USB 1/a"))
        await #expect(throws: VolumeProblem.self) { _ = try await prepare(.second, "USB 1/b") }
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "USB 1/b")))
        try await finish(prepare(.second, "USB 2/a"))
        #expect(try settings(.second)?.placeName == "Test")
        await #expect(throws: VolumeProblem.self) { _ = try await prepare(.first, "USB 2/b") }
        // The place itself may move to another folder of its disk.
        _ = try await prepare(.second, "USB 2/c")

        // Settings that came along from another Mac say nothing about this one.
        let folder = try JSONStore(folder: secondFolder)
        var old = try #require(try folder.read(Configuration.self, from: FileName.config))
        old.host = "another Mac"
        try folder.write(old, to: FileName.config)
        try await finish(prepare(.first, "USB 2/b"))
        withExtendedLifetime(disks) {}
    }

    @Test func twoSetupsCannotFinishOnTheSameDisk() async throws {
        let disks = try ["USB 1", "USB 2"].map {
            try MemoryDisk(at: scratch.url.appending(path: $0))
        }
        func prepare(_ place: Place, _ folder: String) async throws -> Setup {
            let setup = fixture.setup(place, allowsAnyDisk: false)
            try await setup.prepare(.folder(scratch.url.appending(path: folder)))
            return setup
        }
        func finish(_ setup: Setup) async throws {
            try await setup.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        try await finish(prepare(.first, "USB 1/a"))
        let (first, second) = try await (
            prepare(.first, "USB 2/first"), prepare(.second, "USB 2/second")
        )
        try await finish(second)
        let before = try fileOfFirst()
        await #expect(throws: VolumeProblem.self) { try await finish(first) }
        #expect(try fileOfFirst() == before)
        withExtendedLifetime(disks) {}
    }

    @Test func aKeyThatIsEnteredAgainIsOnlyThatOfItsPlace() async throws {
        try await fixture.finish()
        try await fixture.finish(.second, on: otherDisk)
        let key = try fixture.savedKey
        fixture.secrets.lock("second-recovery-key")
        try await fixture.setup(.second).enterKeysAgain(key, s3Keys: nil)
        #expect(try self.key(.second) == key.text)

        // The first place got a new key, for example because the old one was lost.
        try fixture.secrets.remove(SecretName.recoveryKey)
        let other = RecoveryKey.random()
        try fixture.secrets.add(other.text, for: SecretName.recoveryKey)
        await #expect(throws: RepositoryError.self) {
            try await fixture.setup(.second).enterKeysAgain(other, s3Keys: nil)
        }
        try await fixture.setup(.second).enterKeysAgain(key, s3Keys: nil)
        #expect(try self.key(.first) == other.text && self.key(.second) == key.text)
    }

    /// Entering it again in the settings is easier, but works only for a place that is in them.
    @Test func whatHelpsWithAnUnreadableKeyDependsOnItsPlace() async throws {
        try await fixture.finish()
        // As a second place leaves it behind when it is removed.
        try fixture.secrets.add(fixture.savedKey.text, for: "second-recovery-key")
        fixture.secrets.lock("second-recovery-key")
        let leftOver = await #expect(throws: SetupProblem.self) {
            try await fixture.setup(.second).prepare(.folder(otherDisk))
        }
        #expect(leftOver?.description.contains("“second-recovery-key”") == true)
        #expect(leftOver?.description.contains("in Settings") == false)

        fixture.secrets.lock(SecretName.recoveryKey)
        let inUse = await #expect(throws: SetupProblem.self) {
            try await fixture.setup().prepare(.folder(otherDisk))
        }
        #expect(inUse?.description.contains("enter the key again in Settings") == true)
    }

    @Test func itDoesNotFinishWithAKeyThatDoesNotOpenIt() async throws {
        try await fixture.finish()
        let first = try fileOfFirst()
        let setup = fixture.setup(.second)
        try await setup.prepare(.folder(otherDisk))
        let secrets = fixture.secrets.entries(of: .second)
        let other = RecoveryKey.random()
        try secrets.remove(SecretName.recoveryKey)
        try secrets.add(other.text, for: SecretName.recoveryKey)
        let groups = Dictionary(
            uniqueKeysWithValues: RecoveryKey.randomGroups().map { ($0, other.groups[$0 - 1]) })
        await #expect(throws: RepositoryError.self) {
            try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        }
        #expect(try settings(.second) == nil && fileOfFirst() == first)
    }

    /// Two keys would mean that one of the sheets is wrong, and nobody would notice before a restore.
    @Test func ifTheOtherKeyCannotBeReadNoNewOneIsMade() async throws {
        try await fixture.finish()
        fixture.secrets.lock(SecretName.recoveryKey)
        await #expect(throws: SetupProblem.self) {
            try await fixture.setup(.second).prepare(.folder(otherDisk))
        }
        #expect(try key(.second) == nil)
    }

    @Test func ifTheFirstKeyIsMissingItHasToBeEnteredFirst() async throws {
        try await fixture.finish()
        let key = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        await #expect(throws: SetupProblem.missingKeyOfFirstPlace) {
            try await fixture.setup(.second).prepare(.folder(otherDisk))
        }
        #expect(try self.key(.second) == nil && self.key(.first) == nil)
        try await fixture.setup().enterKeysAgain(key, s3Keys: nil)
        try await fixture.finish(.second, on: otherDisk)
        #expect(try self.key(.second) == key.text)
    }

    @Test func aLostKeyIsTakenFromTheOtherPlace() async throws {
        try await fixture.finish()
        try await fixture.finish(.second, on: otherDisk)
        let key = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        try await fixture.setup().prepare(.folder(scratch.url.appending(path: "third")))
        #expect(try fixture.savedKey == key)
    }

    /// It is the key of the first place, which is in use already.
    @Test func theSheetForTheSecondPlaceIsOnlyForTheOwner() async throws {
        try await fixture.finish()
        let asked = Mutex(0)
        let setup = fixture.setup(.second) { asked.withLock { $0 += 1 } }
        try await setup.prepare(.folder(otherDisk))
        let sheet = try await setup.recoverySheet(forSetup: true)
        #expect(asked.withLock { $0 } == 1)
        #expect(sheet.place.allSatisfy { $0.value.hasSuffix("/other disk") })
        let refused = fixture.setup(.second) { throw OwnerNotConfirmed(reason: "no") }
        try await refused.prepare(.folder(otherDisk))
        await #expect(throws: OwnerNotConfirmed.self) {
            try await refused.recoverySheet(forSetup: true)
        }
        // Also while the settings of the other place are damaged.
        try await fixture.finish(.second, on: otherDisk)
        try Data("damaged".utf8).write(
            to: fixture.store.folder.appending(path: FileName.config))
        let first = fixture.setup { throw OwnerNotConfirmed(reason: "no") }
        try await first.prepare(.folder(scratch.url.appending(path: "third")))
        await #expect(throws: OwnerNotConfirmed.self) {
            try await first.recoverySheet(forSetup: true)
        }
    }

    @Test func damagedSettingsOfOnePlaceAreReplacedByItsSetup() async throws {
        try await fixture.finish()
        try await fixture.finish(.second, on: otherDisk)
        let first = try fileOfFirst()
        let file = secondFolder.appending(path: FileName.config)
        try Data("damaged".utf8).write(to: file)
        #expect(throws: DamagedSettings(place: .second)) { try settings(.second) }
        #expect(try settings(.first) != nil)
        try await fixture.finish(.second, on: scratch.url.appending(path: "third"))
        let second = try #require(try settings(.second))

        try Data("damaged".utf8).write(
            to: fixture.store.folder.appending(path: FileName.config))
        #expect(throws: DamagedSettings()) { try settings(.second) }
        try await fixture.finish(on: scratch.url.appending(path: "fourth"))
        #expect(try fileOfFirst() != first)
        #expect(try settings(.second) == second)
    }
}

/// Both places together, as the app and Terminal use them.
@Suite(.ownThreads)
struct SecondPlaceBackendTests {
    private let fixture: SetupFixture
    private var scratch: Scratch { fixture.scratch }
    private let launchctl: URL
    private let app: URL

    init() throws {
        fixture = try SetupFixture()
        // Fails if there is a file "refuse-<command>-<job>".
        launchctl = try fixture.scratch.fakeRestic(
            """
            cd '\(fixture.scratch.url.path)'
            for last; do :; done
            job=$(basename "$last" .plist)
            echo "$1 $job" >>calls
            [ -f "refuse-$1-$job" ] && exit 5
            case $1 in
              print) [ -f "loaded-$job" ] || exit 113 ;;
              bootout) [ -f "loaded-$job" ] || exit 3; rm "loaded-$job" ;;
              bootstrap) touch "loaded-$job" ;;
            esac
            """
        ).executable
        app = try fixture.scratch.fakeApp()
    }

    private func backend(_ place: Place) -> LiveBackend {
        LiveBackend(
            place: place, store: fixture.store, secrets: fixture.secrets,
            restic: scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"),
            launchJob: LaunchJob(
                program: app, folder: scratch.url.appending(path: "LaunchAgents"),
                launchctl: launchctl),
            home: scratch.path(of: "home"), setup: fixture.setup(place))
    }

    private func setUp(_ place: Place) async throws {
        let backend = backend(place)
        try await backend.prepare(
            .folder(place == .first ? fixture.disk : scratch.url.appending(path: "disk 2")))
        try await backend.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
    }

    private func calls() throws -> String {
        try String(contentsOfFile: scratch.path(of: "calls"), encoding: .utf8)
    }

    private func jobs() -> [String] {
        ["app.backfetch.job", "app.backfetch.job.second"].filter {
            FileManager.default.fileExists(atPath: scratch.path(of: "loaded-\($0)"))
        }
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: scratch.path(of: "LaunchAgents"))
            .sorted()
    }

    @Test func withOnePlaceNothingIsDoneForASecond() async throws {
        try await setUp(.first)
        let first = backend(.first)
        #expect(try await backend(.second).situation() == .notSetUp)
        await #expect(throws: NotSetUp.self) { try await backend(.second).backUpNow() }
        try await backend(.second).repairBackgroundJob()
        try await first.repairBackgroundJob()
        try await first.turnOff()
        try await first.repairBackgroundJob()
        try await first.turnOn()
        #expect(try !calls().contains("second"))
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.store.folder.appending(path: "second").path))
        #expect(try files() == ["app.backfetch.job.plist", "app.backfetch.login.plist"])
    }

    @Test func eachPlaceHasItsOwnJobAndRequest() async throws {
        try await setUp(.first)
        try await setUp(.second)
        #expect(jobs().count == 2)
        try await backend(.second).backUpNow()
        #expect(try !BackupRequest.take(from: backend(.first).store))
        #expect(try BackupRequest.take(from: backend(.second).store))
        #expect(try calls().contains("kickstart app.backfetch.job.second\n"))
        #expect(try !calls().contains("kickstart app.backfetch.job\n"))
        // While one backup runs, the other can start, and stopping it leaves the first alone.
        try await BackupLock.running(in: backend(.first).store) {
            #expect(try await backend(.first).situation() == .running(nil, Status()))
            #expect(try await backend(.second).situation() == .idle(Status()))
            try await backend(.second).backUpNow()
            #expect(try BackupRequest.take(from: backend(.second).store))
        }
        try await backend(.second).stop()
        #expect(try calls().contains("kill app.backfetch.job.second\n"))
        #expect(try !calls().contains("kill app.backfetch.job\n"))
    }

    @Test func aChangeCountsWhereItBelongs() async throws {
        try await setUp(.first)
        try await setUp(.second)
        let store = backend(.second).store
        let own = try Data(contentsOf: store.folder.appending(path: FileName.config))
        let selection = Selection(scope: .everything)
        try await backend(.second).change(selection)
        try await backend(.second).setOpensAtLogin(false)
        for place in Place.allCases {
            let settings = try #require(try await backend(place).settings())
            #expect(settings.selection == selection && settings.opensAtLogin == false)
        }
        #expect(try Data(contentsOf: store.folder.appending(path: FileName.config)) == own)
        // The second place does not turn opening at login on again.
        try await backend(.second).repairBackgroundJob()
        #expect(try !files().contains("app.backfetch.login.plist"))

        var server = try #require(
            try store.read(Configuration.self, from: FileName.config))
        server.destination = .s3(
            try .init(
                endpoint: "https://s3.example.com", bucket: "a", prefix: nil, region: "eu"))
        try store.write(server, to: FileName.config)
        try await backend(.second).setSizeLimit(5)
        #expect(try await backend(.second).settings()?.sizeLimit == 5)
        #expect(try await backend(.first).settings()?.sizeLimit == nil)
        server.sizeLimit = 5
        #expect(try store.read(Configuration.self, from: FileName.config) == server)

        // A higher limit is tried at once, and its place says so.
        var status = Status()
        status.planTidyUp(now: .now, problem: "too little space", inDays: 1, sizeLimit: 5)
        for place in Place.allCases {
            try backend(place).store.write(status, to: FileName.status)
        }
        let words = "The next backup tries to make room again."
        #expect(try await !backend(.second).situation().words(now: .now).contains(words))
        try await backend(.second).setSizeLimit(6)
        #expect(try await backend(.second).situation().words(now: .now).contains(words))
        #expect(try await !backend(.first).situation().words(now: .now).contains(words))
    }

    @Test(arguments: Place.allCases)
    func turningOffIsForBoth(through place: Place) async throws {
        try await setUp(.first)
        try await setUp(.second)
        // If launchd refuses one of them, the other is off all the same.
        try scratch.write("", to: "refuse-bootout-app.backfetch.job.second")
        await #expect(throws: LaunchProblem.notTurnedOff(5)) { try await backend(place).turnOff() }
        #expect(jobs() == ["app.backfetch.job.second"])
        try FileManager.default.removeItem(
            atPath: scratch.path(of: "refuse-bootout-app.backfetch.job.second"))
        try await backend(place).repairBackgroundJob()
        #expect(try jobs().isEmpty && files().isEmpty)
        for place in Place.allCases {
            #expect(try await backend(place).situation() == .turnedOff(Status()))
            await #expect(throws: TurnedOff.self) { try await backend(place).backUpNow() }
            try await backend(place).repairBackgroundJob()
        }
        #expect(jobs().isEmpty)

        // The same when turning on.
        try scratch.write("", to: "refuse-bootstrap-app.backfetch.job")
        await #expect(throws: LaunchProblem.notTurnedOn(5)) { try await backend(place).turnOn() }
        #expect(jobs() == ["app.backfetch.job.second"])
        try FileManager.default.removeItem(
            atPath: scratch.path(of: "refuse-bootstrap-app.backfetch.job"))
        try await backend(.first).repairBackgroundJob()
        #expect(jobs().count == 2)
        #expect(try await backend(.second).situation() == .idle(Status()))
    }

    enum Break: CaseIterable { case atTheJob, atTheSettings, never }

    @Test(arguments: Break.allCases)
    func removedItIsGoneOrStillWorks(broken: Break) async throws {
        try await setUp(.first)
        try await setUp(.second)
        let second = backend(.second)
        try second.secrets.add("id", for: SecretName.s3KeyID)
        try fixture.secrets.add("id of the first", for: SecretName.s3KeyID)
        let disk = scratch.url.appending(path: "disk 2")
        let stored = try FileManager.default.subpathsOfDirectory(atPath: disk.path)
        let first = try Data(
            contentsOf: fixture.store.folder.appending(path: FileName.config))

        switch broken {
        case .atTheJob:
            try scratch.write("", to: "refuse-bootout-app.backfetch.job.second")
            await #expect(throws: LaunchProblem.self) { try await second.removeSecondPlace() }
            try FileManager.default.removeItem(
                atPath: scratch.path(of: "refuse-bootout-app.backfetch.job.second"))
        case .atTheSettings:
            try await BackupLock.running(in: second.store) {
                await #expect(throws: BackupLock.Busy.self) {
                    try await second.removeSecondPlace()
                }
            }
        case .never: break
        }
        if broken != .never {
            #expect(try await second.situation() == .idle(Status()))
            try await second.repairBackgroundJob()
            #expect(jobs().count == 2 && FileManager.default.fileExists(atPath: disk.path))
        }
        // Through either, and once more does no harm.
        try await backend(broken == .never ? .first : .second).removeSecondPlace()
        try await second.removeSecondPlace()
        #expect(jobs() == ["app.backfetch.job"])
        #expect(try await second.situation() == .notSetUp)
        #expect(try await backend(.first).situation() == .idle(Status()))
        #expect(
            try Data(contentsOf: fixture.store.folder.appending(path: FileName.config)) == first)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: disk.path) == stored)
        #expect(try second.secrets.secret(for: SecretName.s3KeyID) == nil)
        #expect(try fixture.secrets.secret(for: SecretName.s3KeyID) == "id of the first")
        // The sheet and the backups there still need it.
        #expect(try second.secrets.secret(for: SecretName.recoveryKey) != nil)
    }

    /// All that restoring needs is its own settings and its key.
    @Test(arguments: ["damaged", nil])
    func withoutTheSettingsOfTheFirstPlaceTheSecondStillRestores(content: String?) async throws {
        try scratch.write("precious", to: "home/Documents/a.txt")
        try await setUp(.first)
        try await setUp(.second)
        let second = backend(.second)
        let job = BackupJob(
            store: second.store, secrets: second.secrets, restic: second.restic,
            cacheDirectory: second.cacheDirectory, home: second.home, place: .second)
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        let key = try fixture.savedKey

        let file = fixture.store.folder.appending(path: FileName.config)
        try FileManager.default.removeItem(at: file)
        if let content { try Data(content.utf8).write(to: file) }
        // Backups need both.
        await #expect(throws: DamagedSettings()) { try await second.situation() }
        let snapshot = try #require(try await second.snapshots().first)
        let source = scratch.path(of: "home/Documents")
        let target = scratch.url.appending(path: "restored")
        #expect(
            try await second.restore([source], from: snapshot.id, into: target) { _ in }
                == .complete)
        #expect(
            try String(contentsOfFile: target.path + source + "/a.txt", encoding: .utf8)
                == "precious")
        #expect(
            try await second.recoverySheet(forSetup: false).place.contains {
                $0.value.hasSuffix("/disk 2")
            })
        fixture.secrets.lock(SecretName.inSecondPlace(SecretName.recoveryKey))
        try await second.enterKeysAgain(key, s3Keys: nil)
        #expect(try await second.snapshots().count == 1)
    }

    /// Terminal can turn the job on again in the moment in which the app removes the place.
    @Test func aJobWithoutItsPlaceIsRemoved() async throws {
        try await setUp(.first)
        try await setUp(.second)
        let second = backend(.second)
        try await second.removeSecondPlace()
        try second.launchJob.install()
        #expect(jobs().count == 2)
        try await second.repairBackgroundJob()
        #expect(jobs() == ["app.backfetch.job"])
        #expect(try !files().contains("app.backfetch.job.second.plist"))
    }

    @Test func whileTurnedOffDamagedSettingsOfTheSecondPlaceCanWait() async throws {
        try await setUp(.first)
        try await setUp(.second)
        let second = backend(.second)
        try await second.turnOff()
        try Data("damaged".utf8).write(
            to: second.store.folder.appending(path: FileName.config))
        #expect(try await second.situation() == .turnedOff(nil))
        try await second.turnOn()
        await #expect(throws: DamagedSettings(place: .second)) { try await second.situation() }
    }

    /// The question is about both, and there is only one file for the answer.
    @Test func oneOfTwoSheetsIsNoAnswerToTheYearlyQuestion() async throws {
        try await setUp(.first)
        let old = SheetReminder(seen: Date(timeIntervalSince1970: 0))
        try await backend(.first).save(old)
        try await setUp(.second)
        for place in Place.allCases {
            _ = try await backend(place).recoverySheet(forSetup: false)
        }
        #expect(try await backend(.first).sheetReminder() == old)
        #expect(try await backend(.second).sheetReminder() == nil)
        try await backend(.second).removeSecondPlace()
        _ = try await backend(.first).recoverySheet(forSetup: false)
        #expect(try await backend(.first).sheetReminder() != old)
    }

    @Test func aSecondPlaceWithDamagedSettingsCanBeRemoved() async throws {
        try await setUp(.first)
        try await setUp(.second)
        let second = backend(.second)
        try Data("damaged".utf8).write(
            to: second.store.folder.appending(path: FileName.config))
        await #expect(throws: DamagedSettings(place: .second)) { try await second.situation() }
        #expect(try await backend(.first).situation() == .idle(Status()))
        try await second.removeSecondPlace()
        #expect(try await second.situation() == .notSetUp)
        #expect(jobs() == ["app.backfetch.job"])
    }
}

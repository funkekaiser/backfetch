import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// The list of destinations as the app uses it: adding, removing and repairing, also if that is cut short or something
/// refuses.
@Suite(.ownThreads)
struct DestinationListTests {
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

    /// Like starting the app again: nothing in memory is left.
    private func open() -> LiveBackend {
        LiveBackend(
            root: fixture.store, secrets: fixture.secrets,
            restic: scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"),
            launchJobs: LaunchJobs(
                program: app, folder: scratch.url.appending(path: "LaunchAgents"),
                launchctl: launchctl),
            home: scratch.path(of: "home"), setup: fixture.setup())
    }

    private func disk(_ number: Int) -> URL { scratch.url.appending(path: "disk \(number)") }

    @discardableResult
    private func add(_ number: Int) async throws -> UUID {
        let backend = open()
        try await backend.prepare(.folder(disk(number)))
        return try await backend.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
    }

    private func addThree() async throws -> [UUID] {
        var ids: [UUID] = []
        for number in 0..<3 { ids.append(try await add(number)) }
        return ids
    }

    private func label(_ id: UUID) -> String { "app.backfetch.job.\(id.uuidString)" }

    private func refuse(_ command: String, _ id: UUID, _ isRefused: Bool = true) throws {
        let name = "refuse-\(command)-\(label(id))"
        if isRefused {
            try scratch.write("", to: name)
        } else {
            try FileManager.default.removeItem(atPath: scratch.path(of: name))
        }
    }

    private func calls(_ command: String) throws -> [String] {
        try String(contentsOfFile: scratch.path(of: "calls"), encoding: .utf8)
            .split(separator: "\n").filter { $0.hasPrefix(command) }.map(String.init)
    }

    /// The jobs that launchd has.
    private func loaded() throws -> Set<String> {
        Set(
            try FileManager.default.contentsOfDirectory(atPath: scratch.url.path)
                .filter { $0.hasPrefix("loaded-") }.map { String($0.dropFirst(7)) })
    }

    /// The files for launchd, without that for opening at login.
    private func files() throws -> Set<String> {
        Set(
            try FileManager.default.contentsOfDirectory(atPath: scratch.path(of: "LaunchAgents"))
                .map { String($0.dropLast(".plist".count)) }
                .filter { $0 != "app.backfetch.login" })
    }

    private func expectJobs(
        _ ids: [UUID], _ location: SourceLocation = #_sourceLocation
    ) throws {
        let labels = Set(ids.map(label))
        #expect(try loaded() == labels && files() == labels, sourceLocation: location)
    }

    /// What the app does every hour. Each problem stays with its part.
    private func repair() async throws {
        try? await open().repairSharedParts()
        for destination in try await open().settings()?.destinations ?? [] {
            try? await open().destination(destination.id).repairBackgroundJob()
        }
    }

    private func listed() throws -> [UUID] { try fixture.settings()?.destinations.map(\.id) ?? [] }

    private func write(_ text: String?) throws {
        let file = fixture.store.folder.appending(path: FileName.config)
        try FileManager.default.removeItem(at: file)
        if let text { try Data(text.utf8).write(to: file) }
    }

    // MARK: - Adding

    @Test func anotherDestinationChangesNothingForTheOthers() async throws {
        let first = try await add(0)
        let before = try #require(try fixture.settings())
        let key = try fixture.savedKey
        let stored = try FileManager.default.subpathsOfDirectory(atPath: disk(0).path)
        let second = try await add(1)
        let third = try await add(2)
        let settings = try #require(try fixture.settings())
        #expect(try listed() == [first, second, third])
        #expect(settings.destinations[0] == before.destinations[0])
        #expect(settings.selection == before.selection)
        #expect(Set(settings.destinations.map(\.name)).count == 3)
        #expect(Set(settings.destinations.map(\.repositoryID)).count == 3)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: disk(0).path) == stored)
        // One key for all.
        #expect(try fixture.savedKey == key && fixture.canOpen())
        try expectJobs([first, second, third])
    }

    /// What is backed up is decided once. Setup asks again only if there is nothing to go by.
    @Test func theSelectionOfALaterSetupDoesNotCount() async throws {
        let selection = Selection(scope: .everything)
        try await fixture.finish(on: disk(0), selection: selection)
        try await fixture.finish(on: disk(1), selection: Selection())
        #expect(try fixture.settings()?.selection == selection)
        for id in try listed() { try await open().remove(id) }
        try await fixture.finish(on: disk(2), selection: Selection())
        #expect(try fixture.settings()?.selection == Selection())
    }

    /// The new backups would not start, or would turn on what the user has turned off.
    @Test func whileTurnedOffNothingIsAdded() async throws {
        try await add(0)
        let backend = open()
        try await backend.prepare(.folder(disk(1)))
        try await open().turnOff()
        await #expect(throws: TurnedOff.self) {
            _ = try await backend.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        await #expect(throws: TurnedOff.self) { try await add(2) }
        #expect(!FileManager.default.fileExists(atPath: disk(2).path))
        #expect(try listed().count == 1 && loaded().isEmpty)
    }

    /// Until its first backup is finished, a repository is as empty as that of a setup that was broken off, and it opens
    /// with the same key.
    @Test(arguments: 0..<3)
    func theRepositoryOfAnyOtherDestinationIsRefused(number: Int) async throws {
        let ids = try await addThree()
        await #expect(throws: RepositoryError.alreadyExists) {
            try await open().prepare(.folder(disk(number)))
        }
        // Not if it was only begun, or removed again.
        try await open().prepare(.folder(disk(3)))
        try await open().prepare(.folder(disk(3)))
        try await open().remove(ids[number])
        #expect(try await add(number) != ids[number])
    }

    /// Both setups are open at the same time, and neither has saved anything yet.
    @Test(arguments: [0, 2])
    func twoSetupsAtOnceCannotUseTheSameRepository(others: Int) async throws {
        for number in 0..<others { try await add(number) }
        let (first, second) = (fixture.setup(), fixture.setup())
        try await first.prepare(.folder(disk(3)))
        try await second.prepare(.folder(disk(3)))
        let groups = try fixture.groups()
        let results = await withTaskGroup(of: Result<UUID, any Error>.self) { group in
            for setup in [first, second] {
                group.addTask {
                    do {
                        return .success(
                            try await setup.finishSetup(
                                keyGroups: groups, selection: Selection(), sizeLimit: nil))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        var problems: [RepositoryError] = []
        for case .failure(let error as RepositoryError) in results { problems.append(error) }
        #expect(problems == [.alreadyExists])
        #expect(try listed().count == others + 1)
    }

    /// Two backups on one disk are lost together.
    @Test func theDiskOfAnyOtherDestinationIsRefused() async throws {
        let disks = try (1...3).map {
            try MemoryDisk(at: scratch.url.appending(path: "USB \($0)"))
        }
        func prepare(_ folder: String) async throws -> Setup {
            let setup = fixture.setup(allowsAnyDisk: false)
            try await setup.prepare(.folder(scratch.url.appending(path: folder)))
            return setup
        }
        func finish(_ setup: Setup) async throws -> UUID {
            try await setup.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        let first = try await finish(prepare("USB 1/a"))
        _ = try await finish(prepare("USB 2/a"))
        // At the same time.
        let (one, other) = try await (prepare("USB 3/a"), prepare("USB 3/b"))
        _ = try await finish(one)
        await #expect(throws: VolumeProblem.self) { _ = try await finish(other) }
        for number in 1...3 {
            await #expect(throws: VolumeProblem.self) { _ = try await prepare("USB \(number)/c") }
            #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "USB \(number)/c")))
        }
        #expect(try fixture.settings()?.destinations.map(\.name) == ["Test", "Test 2", "Test 3"])

        // The way to another folder on the same disk.
        try await open().remove(first)
        _ = try await finish(prepare("USB 1/b"))
        // Settings that came along from another Mac say nothing about this one.
        var copied = try #require(try fixture.settings())
        copied.host = "another Mac"
        try fixture.saved.save(copied)
        _ = try await finish(prepare("USB 2/b"))
        #expect(try listed().count == 1)
        withExtendedLifetime(disks) {}
    }

    // MARK: - Adding that is cut short

    enum AddingStep: CaseIterable { case login, settings, folder }

    /// The app can crash or lose power after each step. Then the destination is either in the list, and gets its job, or
    /// it is not, and has none.
    @Test(arguments: AddingStep.allCases)
    func cutShortWhileAddingItIsThereOrNot(after step: AddingStep) async throws {
        let ids = [try await add(0), try await add(1)]
        let setup = fixture.setup()
        try await setup.prepare(.folder(disk(2)))
        let before = try Data(
            contentsOf: fixture.store.folder.appending(path: FileName.config))
        // Up to the commit, without what follows it.
        let new = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try !fixture.saved.folders().contains(new))
        switch step {
        case .login:
            try before.write(to: fixture.store.folder.appending(path: FileName.config))
        case .settings: break
        case .folder: _ = try fixture.saved.createStore(of: new)
        }
        try expectJobs(ids)

        let isListed = step != .login
        #expect(
            try await open().destination(new).situation()
                == (isListed ? .idle(Status()) : .notSetUp))
        try await repair()
        try expectJobs(isListed ? ids + [new] : ids)
        #expect(try listed() == (isListed ? ids + [new] : ids))
        // Either way, the user can go on.
        if !isListed {
            #expect(try await add(2) != new)
            #expect(try listed().count == 3)
        }
        #expect(try fixture.canOpen())
    }

    /// The folder for launchd cannot be changed, for example. That has to be said, and the destination stays.
    @Test func withoutItsJobTheNewDestinationIsThereAndSaysSo() async throws {
        try await add(0)
        // Launchd refuses everything new, whatever its name is.
        let working = try String(contentsOf: launchctl, encoding: .utf8)
        try working.replacingOccurrences(of: "bootstrap) touch", with: "bootstrap) exit 5; touch")
            .write(to: launchctl, atomically: false, encoding: .utf8)
        let off = await #expect(throws: HourlyBackupsOff.self) { try await add(1) }
        #expect(off?.reason == LaunchProblem.notTurnedOn(5).description)
        #expect(try off?.destination == listed().last && listed().count == 2)
        #expect(try loaded().count == 1)
        try working.write(to: launchctl, atomically: false, encoding: .utf8)
        try await repair()
        try expectJobs(listed())
    }

    // MARK: - Removing

    enum Break: CaseIterable { case atTheJob, whileItStillRuns, never }

    @Test(arguments: 0..<3, Break.allCases)
    func removedItIsGoneOrStillWorks(number: Int, broken: Break) async throws {
        let ids = try await addThree()
        let id = ids[number]
        let left = ids.filter { $0 != id }
        for other in ids {
            try fixture.secrets.entries(of: other).add("id of \(other)", for: SecretName.s3KeyID)
        }
        let key = try fixture.savedKey
        let stored = try FileManager.default.subpathsOfDirectory(atPath: disk(number).path)
        let entries = try #require(try fixture.settings()).destinations

        switch broken {
        case .atTheJob:
            try refuse("bootout", id)
            await #expect(throws: LaunchProblem.self) { try await open().remove(id) }
            try refuse("bootout", id, false)
        case .whileItStillRuns:
            try await BackupLock.held(in: fixture.saved.createStore(of: id)) {
                await #expect(throws: BackupLock.Busy.self) { try await open().remove(id) }
            }
        case .never: break
        }
        if broken != .never {
            #expect(try await open().destination(id).situation() == .idle(Status()))
            try await repair()
            try expectJobs(ids)
        }
        try await open().remove(id)
        // Once more does no harm.
        try await open().remove(id)
        try await repair()
        try expectJobs(left)
        #expect(try fixture.settings()?.destinations == entries.filter { $0.id != id })
        #expect(try await open().destination(id).situation() == .notSetUp)
        for other in left {
            #expect(try await open().destination(other).situation() == .idle(Status()))
            #expect(
                try fixture.secrets.entries(of: other).secret(for: SecretName.s3KeyID) != nil)
        }
        #expect(try fixture.secrets.entries(of: id).secret(for: SecretName.s3KeyID) == nil)
        #expect(try !fixture.saved.folders().contains(id))
        // Its backups stay, and the key that opens them.
        #expect(
            try FileManager.default.subpathsOfDirectory(atPath: disk(number).path) == stored)
        #expect(try fixture.savedKey == key)
        #expect(try await open().openExisting(.folder(disk(number)), key: key).snapshots().isEmpty)
    }

    /// After each step of removing, the destination is either still in the list with its job, or gone without one.
    @Test func cutShortWhileRemovingItIsRepaired() async throws {
        let ids = try await addThree()
        // After its job was removed, and nothing else.
        try open().launchJobs.remove(ids[1])
        try expectJobs([ids[0], ids[2]])
        try await repair()
        try expectJobs(ids)

        // After it was taken off the list. Its login and its folder are left.
        let entries = fixture.secrets.entries(of: ids[1])
        try entries.add("id", for: SecretName.s3KeyID)
        _ = try fixture.saved.createStore(of: ids[1])
        try open().launchJobs.remove(ids[1])
        try fixture.saved.change { $0.remove(ids[1]) }
        // Terminal could turn the job on again in that moment.
        try open().launchJobs.install(ids[1])
        try await repair()
        try expectJobs([ids[0], ids[2]])
        #expect(try entries.secret(for: SecretName.s3KeyID) == nil)
        #expect(try !fixture.saved.folders().contains(ids[1]))
    }

    @Test func allCanBeRemovedAndTheKeyStays() async throws {
        let ids = try await addThree()
        let key = try fixture.savedKey
        for id in ids { try await open().remove(id) }
        // That is no damage, and not "never set up" either.
        let settings = try #require(try await open().settings())
        #expect(settings.destinations.isEmpty && settings.selection == Selection())
        try await repair()
        try expectJobs([])
        try await open().turnOff()
        try await open().turnOn()
        // The next one gets the same key, because the old backups still need it.
        let new = try await add(3)
        #expect(try fixture.savedKey == key && listed() == [new])
        try expectJobs([new])
        #expect(try fixture.settings()?.isTurnedOff == nil)
    }

    // MARK: - Damaged settings

    @Test(arguments: ["damaged", "{}", nil])
    func damagedSettingsAreNeverNotSetUp(content: String?) async throws {
        let ids = try await addThree()
        for id in ids { _ = try fixture.saved.createStore(of: id) }
        try write(content)
        for id in ids {
            await #expect(throws: DamagedSettings()) {
                try await open().destination(id).situation()
            }
            await #expect(throws: DamagedSettings()) {
                try await open().destination(id).backUpNow()
            }
            await #expect(throws: DamagedSettings()) { try await open().remove(id) }
        }
        await #expect(throws: DamagedSettings()) { try await open().settings() }
        await #expect(throws: DamagedSettings()) { try await open().turnOff() }
        await #expect(throws: DamagedSettings()) { try await open().repairSharedParts() }
        // They say so every hour, and the settings can come back.
        try expectJobs(ids)
        #expect(try fixture.saved.folders().count == 3)

        // Setup again is the way out.
        let key = try fixture.savedKey
        let new = try await add(3)
        #expect(try listed() == [new] && fixture.savedKey == key)
        try await repair()
        try expectJobs([new])
        for number in 0..<3 {
            #expect(
                try await open().openExisting(.folder(disk(number)), key: key).snapshots()
                    .isEmpty)
        }
        let kept = try FileManager.default.contentsOfDirectory(atPath: fixture.store.folder.path)
            .filter { $0.contains("unreadable") }
        #expect(kept.count == (content == nil ? 0 : 1))
    }

    /// Of a version with fixed places. Its jobs would fail every hour, and nothing would remove them.
    @Test func settingsOfAnOlderVersionAskForSetupAndItsJobsGo() async throws {
        let old = ["app.backfetch.job", "app.backfetch.job.second"]
        for label in old {
            try scratch.write("x", to: "LaunchAgents/\(label).plist")
            try scratch.write("", to: "loaded-\(label)")
        }
        let file = #"{"destination":{},"host":"a","repositoryID":"abc","sources":[]}"#
        try Data(file.utf8).write(to: fixture.store.folder.appending(path: FileName.config))
        await #expect(throws: DamagedSettings(isOld: true)) { try await open().settings() }
        #expect(DamagedSettings(isOld: true).description != DamagedSettings().description)
        await #expect(throws: DamagedSettings(isOld: true)) {
            try await open().repairSharedParts()
        }
        #expect(try loaded().isEmpty && files().isEmpty)
        // Nothing else is touched.
        #expect(
            try String(
                contentsOf: fixture.store.folder.appending(path: FileName.config), encoding: .utf8)
                == file)

        for label in old {
            try scratch.write("x", to: "LaunchAgents/\(label).plist")
            try scratch.write("", to: "loaded-\(label)")
        }
        let new = try await add(0)
        try expectJobs([new])
    }

    // MARK: - The key

    /// The way in docs/removing.md if somebody else may have the recovery sheet.
    @Test func withoutDestinationsAndKeyTheNextSetupMakesANewKey() async throws {
        for id in [try await add(0), try await add(1)] { try await open().remove(id) }
        let old = try fixture.savedKey
        // As in Keychain Access.
        try fixture.secrets.remove(SecretName.recoveryKey)
        // The old folder is refused, so nobody goes on with the old key by mistake.
        await #expect(throws: RepositoryError.alreadyExists) { try await add(0) }
        try await add(2)
        let new = try fixture.savedKey
        #expect(new != old)
        await #expect(throws: (any Error).self) {
            try await open().openExisting(.folder(disk(2)), key: old)
        }
        for number in 0..<2 {
            _ = try await open().openExisting(.folder(disk(number)), key: old).snapshots()
        }
    }

    /// Two keys would mean that one of the sheets is wrong, and nobody would notice before a restore.
    @Test func whileAnyDestinationIsListedNoNewKeyIsMade() async throws {
        let ids = [try await add(0), try await add(1)]
        let key = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        try await open().remove(ids[0])
        await #expect(throws: SetupProblem.missingKey) { try await add(2) }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
        await #expect(throws: RepositoryError.self) {
            try await open().destination(ids[1]).enterKeysAgain(.random(), s3Keys: nil)
        }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
        try await open().destination(ids[1]).enterKeysAgain(key, s3Keys: nil)

        fixture.secrets.lock(SecretName.recoveryKey)
        let problem = await #expect(throws: SetupProblem.self) { try await add(2) }
        #expect(problem?.description.contains("“recovery-key”") == true)
        try await open().destination(ids[1]).enterKeysAgain(key, s3Keys: nil)
        try await add(2)
        #expect(try fixture.savedKey == key && fixture.canOpen())
    }

    /// The key is in use already, so it is not only that of a new setup.
    @Test func theSheetForAnotherDestinationIsOnlyForTheOwner() async throws {
        try await add(0)
        try await add(1)
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        try await setup.prepare(.folder(disk(2)))
        let sheet = try await setup.newRecoverySheet()
        #expect(asked.withLock { $0 } == 1)
        #expect(sheet.place.allSatisfy { $0.value.hasSuffix("/disk 2") })
        // Also while the settings are damaged.
        try write("damaged")
        for number in [2, 3] {
            let refused = fixture.setup { throw OwnerNotConfirmed(reason: "no") }
            try await refused.prepare(.folder(disk(number)))
            await #expect(throws: OwnerNotConfirmed.self) {
                try await refused.newRecoverySheet()
            }
        }
    }

    /// The question is about all sheets, and there is only one file for the answer.
    @Test func oneOfSeveralSheetsIsNoAnswerToTheYearlyQuestion() async throws {
        let first = try await add(0)
        let old = SheetReminder(seen: Date(timeIntervalSince1970: 0))
        try await open().save(old)
        let others = [try await add(1), try await add(2)]
        for id in others + [first] {
            let sheet = try await open().destination(id).recoverySheet()
            #expect(sheet.key == (try fixture.savedKey))
        }
        #expect(try await open().sheetReminder() == old)
        for id in others { try await open().remove(id) }
        _ = try await open().destination(first).recoverySheet()
        #expect(try await open().sheetReminder() != old)
    }

    // MARK: - Each its own

    @Test func jobsRequestsAndStopsReachOnlyTheirDestination() async throws {
        let ids = try await addThree()
        let stores = try ids.map { try fixture.saved.createStore(of: $0) }
        try await open().destination(ids[1]).backUpNow()
        #expect(try stores.map { try BackupRequest.take(from: $0) } == [false, true, false])
        #expect(try calls("kickstart") == ["kickstart \(label(ids[1]))"])
        // While one has a backup, another can be asked for one, and be stopped.
        try await BackupLock.held(in: stores[0]) {
            #expect(try await open().destination(ids[0]).situation() == .running(nil, Status()))
            #expect(try await open().destination(ids[1]).situation() == .idle(Status()))
            try await open().destination(ids[1]).backUpNow()
        }
        try await open().destination(ids[1]).stop()
        #expect(try calls("kill") == ["kill \(label(ids[1]))"])
        await #expect(throws: UnknownDestination()) {
            try await open().destination(UUID()).backUpNow()
        }
        #expect(try fixture.saved.folders().count == 3)
    }

    @Test(arguments: 0..<3)
    func whatLaunchdRefusesForOneIsDoneForTheOthers(number: Int) async throws {
        let ids = try await addThree()
        let refused = ids[number]
        try refuse("bootout", refused)
        await #expect(throws: LaunchProblem.notTurnedOff(5)) { try await open().turnOff() }
        #expect(try loaded() == [label(refused)])
        #expect(try await open().settings()?.isTurnedOff == true)
        try refuse("bootout", refused, false)
        try await repair()
        try expectJobs([])
        for id in ids {
            #expect(try await open().destination(id).situation() == .turnedOff(Status()))
            await #expect(throws: TurnedOff.self) {
                try await open().destination(id).backUpNow()
            }
        }

        // The same when turning on.
        try refuse("bootstrap", refused)
        await #expect(throws: LaunchProblem.notTurnedOn(5)) { try await open().turnOn() }
        #expect(try loaded() == Set(ids.filter { $0 != refused }.map(label)))

        // And in the hourly repair, which tells whose job it is.
        for id in ids { try open().launchJobs.remove(id) }
        for id in ids {
            let destination = open().destination(id)
            if id == refused {
                await #expect(throws: LaunchProblem.notTurnedOn(5)) {
                    try await destination.repairBackgroundJob()
                }
            } else {
                try await destination.repairBackgroundJob()
            }
        }
        #expect(try loaded() == Set(ids.filter { $0 != refused }.map(label)))
        try refuse("bootstrap", refused, false)
        try await repair()
        try expectJobs(ids)
    }

    @Test func aSizeLimitIsThatOfItsDestination() async throws {
        let ids = try await addThree()
        let before = try #require(try fixture.settings())
        var settings = BackupSettings(host: before.host, selection: Selection())
        for (index, entry) in before.destinations.enumerated() {
            let destination = Destination.s3(
                try .init(
                    endpoint: "https://s3.example.com", bucket: "bucket-\(index)", prefix: nil,
                    region: "eu"))
            settings.add(
                SavedDestination(
                    id: entry.id, destination: destination, repositoryID: entry.repositoryID))
        }
        try fixture.saved.save(settings)
        try await open().destination(ids[1]).setSizeLimit(5)
        #expect(try fixture.settings()?.destinations.map(\.sizeLimit) == [nil, 5, nil])

        // A higher limit is tried at once, and its destination says so.
        var status = Status()
        status.planTidyUp(now: .now, problem: "too little space", inDays: 1, sizeLimit: 5)
        for id in ids {
            try fixture.saved.createStore(of: id).write(status, to: FileName.status)
        }
        let words = "The next backup tries to make room again."
        #expect(
            try await !open().destination(ids[1]).situation().words(now: .now).contains(words))
        try await open().destination(ids[1]).setSizeLimit(6)
        #expect(
            try await open().destination(ids[1]).situation().words(now: .now).contains(words))
        #expect(
            try await !open().destination(ids[2]).situation().words(now: .now).contains(words))
    }

    @Test(arguments: 0..<3)
    func aDamagedStatusIsOnlyThatOfItsDestination(number: Int) async throws {
        let ids = try await addThree()
        for id in ids { _ = try fixture.saved.createStore(of: id) }
        try Data("{".utf8).write(
            to: fixture.saved.store(of: ids[number]).folder.appending(path: FileName.status))
        for id in ids {
            let destination = open().destination(id)
            if id == ids[number] {
                await #expect(throws: UnreadableStatus.self) { try await destination.situation() }
            } else {
                #expect(try await destination.situation() == .idle(Status()))
            }
        }
    }

    /// Moving to another disk is adding the new one and removing the old one. In between nothing is without backups.
    @Test func theOldestIsReplacedByANewOne() async throws {
        try scratch.write("precious", to: "home/Documents/a.txt")
        let old = try await add(0)
        let backend = open()
        func backUp(to id: UUID) throws -> Status {
            try BackupJob(
                root: fixture.store, id: id, secrets: fixture.secrets, restic: backend.restic,
                cacheDirectory: backend.cacheDirectory, home: backend.home
            ).run()
        }
        #expect(try backUp(to: old).lastAttempt?.outcome == .complete(vanished: []))
        let new = try await add(1)
        #expect(try backUp(to: new).lastAttempt?.outcome == .complete(vanished: []))
        try await open().remove(old)
        #expect(try backUp(to: new).lastAttempt?.outcome == .complete(vanished: []))
        #expect(throws: UnknownDestination()) { try backUp(to: old) }

        #expect(try await open().destination(new).snapshots().count == 2)
        let opened = try await open().openExisting(.folder(disk(0)), key: fixture.savedKey)
        let snapshot = try #require(try await opened.snapshots().first)
        let target = scratch.url.appending(path: "restored")
        let source = scratch.path(of: "home/Documents")
        #expect(
            try await opened.restore([source], from: snapshot.id, into: target) { _ in }
                == .complete)
        #expect(
            try String(contentsOfFile: target.path + source + "/a.txt", encoding: .utf8)
                == "precious")
    }
}

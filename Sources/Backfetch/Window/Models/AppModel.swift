import BackfetchCore
import Foundation
import Observation

/// What the app shows about one place for the backups. Reads the situation again and again, and everything on the screen follows it.
@MainActor @Observable
final class AppModel {
    /// What is known about the backups.
    enum State: Equatable {
        /// Not read yet.
        case loading
        case known(Situation)
        /// The status cannot be read, and the technical reason.
        case unreadable(String)
        /// The way out is to set up Backfetch again, or only the second place.
        case damagedSettings(Place)
    }

    private(set) var state = State.loading
    /// When the state was read. "2 hours ago" refers to it.
    private(set) var now: Date
    /// Why the last thing that the user asked for did not work.
    private(set) var problem: String?
    /// Why the hourly backups may not run. Stays until it is solved.
    var jobProblem: String? { repairProblem ?? (isJobSilent ? Self.silence : nil) }
    private var repairProblem: String?
    /// The job cannot always say itself that it fails, for example if there is no space for its small files.
    private var isJobSilent = false
    private static let silence = """
        No backup has started for hours. Make sure that this Mac has free space, and restart it if that does \
        not help.
        """
    private var isRepairing = false
    /// Whether Backfetch is just being turned on or off.
    private(set) var switching: Switch?
    enum Switch { case on, off, removal }
    /// The last attempt when Backfetch was turned on. Until there is a new one, an old backup is no news.
    private var attemptWhenTurnedOn: Status.Attempt??
    /// Whether the message was copied since the menu was opened.
    private(set) var hasCopied = false
    /// False if macOS does not show our notifications.
    private(set) var mayNotify = true
    /// Whether the menu asks if it should really quit.
    var isAskingToQuit = false
    /// What the restore window shows. Here, because a restore goes on when that window is closed.
    private(set) var restore: RestoreModel
    /// Whether these are not the backups of this Mac.
    private var restoresOthers = false
    private let sheetQuestion: SheetQuestion
    /// Where the backups go, as last read. Kept if the settings can no longer be read.
    private var savedName: String?

    let place: Place
    /// The model of the other place, also while there is none.
    @ObservationIgnored weak var other: AppModel?
    @ObservationIgnored let backend: any Backend
    @ObservationIgnored let mac: any Mac
    @ObservationIgnored private let clock: () -> Date
    /// In seconds. Stands still while the Mac sleeps, like the job.
    @ObservationIgnored private let uptime: () -> TimeInterval
    @ObservationIgnored private var nextRepair: TimeInterval = 0
    /// The last sign that the job runs: when it was seen, and the attempt that was the last one then.
    @ObservationIgnored private var sign: (time: TimeInterval, attempt: Date?)
    @ObservationIgnored private var notices = NoticeSchedule()
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var isMenuOpen = false
    private var request: Request?
    /// The start of the backup that the user has stopped. That it failed is no news.
    private var stopped: Date?

    /// Something that the background job has to do. It only shows in the state after a moment.
    private enum Request {
        case start(Date, lastAttempt: Date?)
        case stop(Date, lastAttempt: Date?)
    }

    /// - Parameter restore: only for pictures of the menu.
    init(
        place: Place = .first, backend: any Backend, mac: any Mac, restore: RestoreModel? = nil,
        clock: @escaping () -> Date = Date.init,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.place = place
        self.backend = backend
        self.restore = restore ?? RestoreModel(backups: backend, mac: mac)
        self.mac = mac
        self.clock = clock
        self.uptime = uptime
        sheetQuestion = SheetQuestion(backend: backend, mac: mac, clock: clock)
        now = clock()
        sign = (uptime(), nil)
    }

    // MARK: Reading the state

    /// Reads the state now and from then on. Once an hour, it also makes sure that macOS starts the backups.
    func watch() {
        watching?.cancel()
        watching = Task {
            while !Task.isCancelled {
                // Not in this task, which ends when the menu opens.
                if uptime() >= nextRepair { Task { await repairJob() } }
                await refresh()
                await lookAtSheetQuestion()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// For tests.
    func stopWatching() { watching?.cancel() }

    /// How long to wait until the state is read again.
    var interval: Duration {
        if isMenuOpen { return .seconds(2) }
        if case .known(.running) = state { return .seconds(2) }
        return request == nil ? .seconds(10) : .seconds(2)
    }

    /// Call it when the menu opens or closes.
    func menuChanged(isOpen: Bool) {
        isMenuOpen = isOpen
        if isOpen {
            watch()
        } else {
            // Not when it opens: what went wrong while it was closed has not been seen yet.
            problem = nil
            isAskingToQuit = false
            hasCopied = false
        }
    }

    /// Reads the state once, and notifies if there is reason to.
    func refresh() async {
        var new: State
        do {
            new = .known(try await backend.situation())
        } catch let error as DamagedSettings {
            new = .damagedSettings(error.place)
        } catch let error as UnreadableStatus {
            new = .unreadable(mac.short(error.reason))
        } catch {
            new = .unreadable(mac.words(for: error))
        }
        let settings = try? await backend.settings()
        let mayNotify = await mac.mayNotify()
        // The first place may not have noticed yet, and only one of the two should say it.
        if place == .second, new == .damagedSettings(.first), let other, other.state != new {
            await other.refresh()
        }
        // An interrupted read says nothing about the backups.
        guard !Task.isCancelled else { return }
        now = clock()
        state = new
        if let settings { savedName = settings.shownPlace }
        self.mayNotify = mayNotify
        checkRequest()
        checkJob()
        if let old = attemptWhenTurnedOn, let status = state.status, status.lastAttempt != old {
            attemptWhenTurnedOn = nil
        }
        guard mayNotify else {
            // Nothing is shown now, so everything is new once notifications are on.
            notices = NoticeSchedule()
            return
        }
        // A state that cannot be read, or damaged settings, are news all the same.
        let isOldNews = attemptWhenTurnedOn != nil && jobProblem == nil && state.status != nil
        // The first place says it already, or the place is just being removed.
        let isQuiet = wasStopped || isOldNews || isCoveredByFirst || switching == .removal
        if !isQuiet, var notice = notices.notice(for: shown, jobProblem: jobProblem, now: now) {
            notice.text = mac.short(withName(notice.text))
            notice.place = place
            await mac.notify(notice)
        }
    }

    /// Makes sure that macOS starts the backups.
    func repairJob() async {
        guard !isRepairing else { return }
        isRepairing = true
        nextRepair = uptime() + 60 * 60
        defer { isRepairing = false }
        do {
            try await backend.repairBackgroundJob()
            repairProblem = nil
        } catch is DamagedSettings {
            // The state says so already.
            repairProblem = nil
        } catch {
            repairProblem = mac.words(for: error)
        }
        await refresh()
    }

    /// Follows the first backup.
    ///
    /// - Parameter jobProblem: why macOS may not start it.
    func setupFinished(jobProblem: String?) async {
        repairProblem = jobProblem
        nextRepair = uptime() + 60 * 60
        // Finishing setup starts it, and launchd may need a moment.
        if jobProblem == nil { request = .start(clock(), lastAttempt: nil) }
        await refresh()
        watch()
        // A new first place also turns Backfetch on again.
        if place == .first, let other, other.isListed { await other.repairJob() }
    }

    // MARK: Two places

    /// Whether the user has this place. There is always a first one, even if it is not set up.
    var isListed: Bool {
        place == .first
            || state != .loading && state != .known(.notSetUp) && !isCoveredByFirst
    }

    /// The second place needs the settings of the first, so a problem with those is the same for both.
    private var isCoveredByFirst: Bool {
        place == .second && state == .damagedSettings(.first) && other?.state == state
    }

    /// What to call this place, or nil if there is only one. Then nothing mentions places.
    var name: String? {
        guard let other, isListed, other.isListed else { return nil }
        let number = place == .first ? "First place" : "Second place"
        guard let savedName else { return number }
        return savedName == other.savedName ? "\(number) (\(savedName))" : savedName
    }

    /// The text with the name of this place before it, if there are two.
    func withName(_ text: String) -> String {
        // The words about damaged settings say which place they are about.
        if case .damagedSettings = state { return text }
        return name.map { "\($0): \(text)" } ?? text
    }

    /// This one, and the other if there is one.
    private var both: [AppModel] {
        [self] + [other].compactMap { $0 }.filter(\.isListed)
    }

    /// Whether the user can stop using this place. The first one can only be changed.
    var canRemove: Bool {
        place == .second && isListed && switching == nil && !restore.isRunning
    }

    /// Ends the backups to the second place and forgets it. Can take a minute, because a running backup is stopped
    /// first.
    func remove() async {
        guard canRemove else { return }
        let lastAttempt = state.status?.lastAttempt?.start
        problem = nil
        request = nil
        switching = .removal
        do {
            try await backend.removeSecondPlace()
            repairProblem = nil
        } catch {
            problem = mac.words(for: error)
        }
        await refresh()
        noteStop(after: lastAttempt)
        switching = nil
    }

    // MARK: The recovery sheet

    /// Nothing else is wrong. The question can wait, a problem cannot. Whoever has turned Backfetch off is not asked
    /// anything until it is on again.
    private var isCalm: Bool {
        state.status != nil && !isTurnedOff
            && both.allSatisfy { !$0.needsAttention && $0.problem == nil }
    }

    /// Whether the menu asks if the recovery sheet is still there.
    var asksAboutSheet: Bool { place == .first && isCalm && sheetQuestion.isDue }

    /// After ``refresh()``, which notifies about problems.
    func lookAtSheetQuestion() async {
        // The key of both is the same, so one question is enough.
        if place == .first, isCalm {
            await sheetQuestion.look(mayNotify: mayNotify, hasTwo: name != nil)
        }
    }

    /// The user still has the sheet.
    func confirmSheet() async {
        do { try await sheetQuestion.confirm() } catch { problem = mac.words(for: error) }
    }

    // MARK: Restoring

    /// Has the restore window show other backups than those of this Mac, until it is closed. A restore that is
    /// still running stays there instead.
    func showInRestore(_ others: any StoredBackups) {
        show(others, areOthers: true)
    }

    /// Has the restore window show earlier versions of this, unless ``keepsRestore``.
    ///
    /// - Parameter selection: what is backed up, if known.
    func showInRestore(_ item: FinderItem, selection: Selection?) {
        if !keepsRestore { show(backend, areOthers: false, item: item, selection: selection) }
    }

    /// Whether the restore window has something that cannot simply be opened again: a restore that is running or
    /// did not get everything, or backups for which the user has typed the recovery key.
    var keepsRestore: Bool {
        if restoresOthers || restore.isChoosingPlace { return true }
        switch restore.work {
        case .none, .done(.complete, _): return false
        case .running, .done, .stopped, .failed: return true
        }
    }

    private func show(
        _ backups: any StoredBackups, areOthers: Bool, item: FinderItem? = nil,
        selection: Selection? = nil
    ) {
        guard !restore.isRunning else { return }
        restore = RestoreModel(backups: backups, mac: mac, item: item, selection: selection)
        restoresOthers = areOthers
    }

    /// Begins afresh the next time. That also forgets the key of other backups.
    func restoreWindowClosed() { show(backend, areOthers: false) }

    /// From which place the restore window restores, or nil if there is only one, or for other backups.
    var restoreName: String? {
        if restoresOthers { return nil }
        return isCoveredByFirst ? savedName ?? "Second place" : name
    }

    /// What to call the place in the restore window if something is not there. Also if there is only one.
    var searchedPlace: String? { restoresOthers ? nil : restoreName ?? savedName }

    var restoreTitle: String { restoreName.map { "Restore from “\($0)”" } ?? "Restore" }

    /// Whether there can be backups of this Mac here. The second place needs nothing of the first for them.
    var hasBackups: Bool { needsSetup ? state == .damagedSettings(place.other) : isListed }

    /// Before setup there is nothing to restore from, except what was opened there.
    var canOpenRestore: Bool { hasBackups || restore.isRunning || restore.work != .none }

    // MARK: What the user can do

    var canBackUp: Bool {
        if switching != nil { return false }
        switch state {
        // With an unreadable status, only a new backup helps.
        case .known(.idle), .unreadable: return request == nil && !isRepairing
        case .loading, .damagedSettings, .known: return false
        }
    }

    var canStop: Bool {
        guard case .known(.running) = state else { return false }
        return request == nil && switching == nil
    }

    func backUpNow() async {
        guard canBackUp else { return }
        await ask(.start(clock(), lastAttempt: state.status?.lastAttempt?.start)) {
            try await self.backend.backUpNow()
        }
        // It may have solved that.
        if jobProblem != nil && problem == nil { await repairJob() }
    }

    func stop() async {
        guard canStop else { return }
        await ask(.stop(clock(), lastAttempt: state.status?.lastAttempt?.start)) {
            try await self.backend.stop()
        }
    }

    var isTurnedOff: Bool {
        guard case .known(.turnedOff) = state else { return false }
        return true
    }

    /// Whether there is something to turn off.
    var canTurnOff: Bool { !needsSetup && !isTurnedOff && switching == nil }

    /// Ends the backups to both places until ``turnOn()``. Can take a minute, because a running backup is stopped first.
    func turnOff() async {
        guard canTurnOff else { return }
        let before = both.map { (model: $0, lastAttempt: $0.state.status?.lastAttempt?.start) }
        await change(.off) { try await self.backend.turnOff() }
        for (model, lastAttempt) in before where model.isTurnedOff {
            model.noteStop(after: lastAttempt)
        }
    }

    /// Goes on with the same settings, and with a backup.
    func turnOn() async {
        guard isTurnedOff, switching == nil else { return }
        let before = both.filter(\.isTurnedOff)
            .map { (model: $0, lastAttempt: $0.state.status?.lastAttempt) }
        for (model, lastAttempt) in before { model.attemptWhenTurnedOn = .some(lastAttempt) }
        await change(.on) {
            try await self.backend.turnOn()
            for (model, lastAttempt) in before {
                model.request = .start(self.clock(), lastAttempt: lastAttempt?.start)
            }
        }
        for (model, _) in before where model.isTurnedOff { model.attemptWhenTurnedOn = nil }
    }

    private func change(_ new: Switch, _ action: () async throws -> Void) async {
        let models = both
        for model in models {
            model.problem = nil
            model.request = nil
            model.switching = new
        }
        do {
            try await action()
            for model in models { model.repairProblem = nil }
        } catch {
            // If the choice was saved, the hourly repair does the rest, and this stays on the screen until then.
            let isSaved = (try? await backend.settings()?.isTurnedOff == true) == (new == .off)
            if isSaved {
                repairProblem = mac.words(for: error)
            } else {
                problem = mac.words(for: error)
            }
        }
        for model in models {
            await model.refresh()
            model.switching = nil
        }
    }

    /// Copies what the menu says, for example for a question to somebody else. Only here are the technical
    /// reasons.
    func copyMessage() {
        let reason =
            if case .unreadable(let reason) = state { reason } else { state.status?.damage }
        mac.copy(
            withName([details, problem, reason].compactMap { $0 }.joined(separator: " ")),
            isSecret: false)
        hasCopied = true
    }

    private func ask(_ request: Request, _ action: () async throws -> Void) async {
        problem = nil
        self.request = request
        do {
            try await action()
            await refresh()
        } catch {
            self.request = nil
            problem = mac.words(for: error)
        }
    }

    /// Whether the job has done what it was asked for. If it takes too long, the user hears about it.
    private func checkRequest() {
        // No backup comes of it, and the state says why.
        if case .damagedSettings = state { request = nil }
        let isRunning = if case .known(.running) = state { true } else { false }
        switch request {
        case .start(let date, let lastAttempt):
            if isRunning || state.status?.lastAttempt?.start != lastAttempt {
                request = nil
            } else if now.timeIntervalSince(date) > 30 {
                request = nil
                problem = "The backup has not started. Please try again."
            }
        case .stop(let date, let lastAttempt):
            if !isRunning {
                request = nil
                noteStop(after: lastAttempt)
            } else if now.timeIntervalSince(date) > 90 {
                request = nil
                problem = "The backup is still running. Please try again."
            }
        case nil: break
        }
    }

    /// Remembers that the user has ended the last backup, unless it was finished just before.
    private func noteStop(after lastAttempt: Date?) {
        if let last = state.status?.lastAttempt, last.start != lastAttempt,
            case .failed = last.outcome
        {
            stopped = last.start
        }
    }

    /// There is always a new attempt, whatever comes of it: after an hour, or later after failures. This allows two
    /// hours more.
    private func checkJob() {
        if case .known(.idle(let status)) = state, status.lastAttempt?.start == sign.attempt {
            isJobSilent = uptime() - sign.time > Schedule.wait(after: status) + 125 * 60
        } else {
            sign = (uptime(), state.status?.lastAttempt?.start)
            isJobSilent = false
        }
    }

    private var wasStopped: Bool {
        stopped != nil && state.status?.lastAttempt?.start == stopped
    }

    // MARK: Words

    /// The state as the user should see it, who knows what they have just asked for.
    private var shown: State {
        guard case .known(.idle(let status)) = state else { return state }
        if case .start = request { return .known(.running(nil, status)) }
        let isCalm = wasStopped && !status.hasLastingProblem(now: now)
        return isCalm ? .known(.stopped(status)) : state
    }

    /// The state in very few words.
    var title: String {
        switch switching {
        case .on: return "Turning on"
        case .off: return "Turning off"
        case .removal: return "Removing"
        case nil: break
        }
        switch request {
        case .start: return "Starting"
        case .stop: return "Stopping"
        case nil: break
        }
        switch shown {
        case .loading: return "One moment"
        case .unreadable, .damagedSettings: return "Needs your attention"
        case .known(let situation):
            // Also if the only problem is that macOS does not start the backups.
            return dog == .needsAttention ? "Needs your attention" : situation.title(now: now)
        }
    }

    /// The state in a few sentences.
    var text: String { withJobProblem(shown.words(now: now)) }

    /// Everything that is known. More than ``text`` only if the backups are damaged.
    var details: String {
        guard case .known(let situation) = shown else { return text }
        return withJobProblem(situation.details(now: now))
    }

    private func withJobProblem(_ words: String) -> String {
        mac.short([jobProblem, words].compactMap { $0 }.joined(separator: " "))
    }

    var isDamaged: Bool { state.status?.damage != nil }

    /// Whether something is wrong, also while a backup runs.
    var needsAttention: Bool { jobProblem != nil || shown.needsAttention(now: now) }

    /// Whether the way on is to set up Backfetch.
    var needsSetup: Bool {
        if case .damagedSettings = state { return true }
        return state == .known(.notSetUp)
    }

    /// What stands above the list of missed files.
    var missedFilesText: String {
        guard case .incomplete(let missed) = state.status?.lastAttempt?.outcome else { return "" }
        // The number, because nobody can tell from a long list. Written the English way, like the words around it.
        let number = missed.count.formatted(.number.locale(Locale(identifier: "en_US")))
        let files = missed.count == 1 ? "file or folder was" : "files or folders were"
        // With damage, no backup can be relied on.
        // It says nothing about all other files: restic does not name everything that goes wrong.
        let others = isDamaged ? "\(details)\n\n" : ""
        return """
            \(others)\(number) \(files) not backed up properly. Backfetch tries again with the next backup. If one can never be backed up, you can \
            leave it out, and Backfetch no longer warns you about it.
            """
    }

    /// What the menu says before it quits.
    var quitText: String {
        let backups =
            isTurnedOff
            ? "Backfetch is turned off, so nothing is being backed up. To turn it on, open it again."
            : needsSetup
                ? "Nothing is being backed up until you set up Backfetch."
                : """
                Your backups go on in the background. But nobody warns you if one fails, until you open Backfetch \
                again.
                """
        // Also of a second place that is not in the menu.
        return [self, other].contains { $0?.restore.isRunning == true }
            ? "A restore is still running. If you quit now, it stays unfinished. \(backups)"
            : backups
    }

    /// What the dog in the menu bar does.
    var dog: Situation.Dog {
        switch shown {
        case .loading: .checking
        case .unreadable, .damagedSettings: .needsAttention
        case .known(let situation):
            switch situation.dog(now: now) {
            case .asleep where jobProblem != nil: .needsAttention
            case let dog: dog
            }
        }
    }

    /// How much of the backup is done, from 0 to 1, or nil if that is not known.
    var progress: Double? {
        guard case .known(.running(let progress, _)) = state, let counters = progress?.counters,
            counters.totalBytes > 0
        else { return nil }
        return min(1, max(0, Double(counters.bytesDone) / Double(counters.totalBytes)))
    }

    /// Whether the last backup missed something, even if it is not known what.
    var hasMissedFiles: Bool {
        guard case .incomplete = state.status?.lastAttempt?.outcome else { return false }
        return true
    }
}

extension AppModel.State {
    /// The lasting status, if it is known.
    var status: Status? {
        guard case .known(let situation) = self else { return nil }
        return situation.status
    }

    func needsAttention(now: Date) -> Bool {
        switch self {
        case .loading, .known(.notSetUp), .known(.stopped), .known(.turnedOff): false
        case .unreadable, .damagedSettings: true
        case .known(.idle(let status)): status.needsAttention(now: now)
        case .known(.running(_, let status)):
            // Nothing is wrong yet while the very first backup runs.
            status.lastAttempt != nil && status.needsAttention(now: now)
        }
    }

    func words(now: Date) -> String {
        switch self {
        case .loading: "Looking at your backups."
        case .unreadable(let reason): UnreadableStatus(reason: reason).description
        case .damagedSettings(let place): DamagedSettings(place: place).description
        case .known(let situation): situation.words(now: now)
        }
    }
}

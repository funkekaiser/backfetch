import BackfetchCore
import Foundation
import Observation

/// What the app shows about one of the backup destinations, and what the user can do there.
@MainActor @Observable
final class DestinationModel: Identifiable {
    /// What is known about the backups there.
    enum State: Equatable {
        /// Not read yet.
        case loading
        case known(Situation)
        /// The status is damaged. The next backup solves that.
        case unreadable(Explanation)
        /// It cannot be read for another reason, which is said to the user.
        case unknown(Explanation)
    }

    /// What happens to it at the moment because of a click elsewhere. All of that can take a minute.
    enum Switch { case on, off, removal }

    nonisolated let id: UUID
    /// The entry in the settings, as last read.
    var saved: SavedDestination
    private(set) var state = State.loading
    /// When the state was read. "2 hours ago" refers to it.
    private(set) var now: Date
    /// Why the last thing that the user asked for did not work.
    var problem: Explanation?
    /// Why its hourly backups may not run. Stays until it is solved.
    var jobProblem: Explanation? { repairProblem ?? (isJobSilent ? Self.silence : nil) }
    private var repairProblem: Explanation?
    /// The job cannot always say itself that it fails, for example if there is no space for its small files.
    private var isJobSilent = false
    private static let silence: Explanation = """
        No backup has started for hours, and Backfetch does not know why. \(Explanation.noHarm) \
        Check that this Mac has free space, then restart it.
        """
    private var isRepairing = false
    private(set) var switching: Switch?
    /// How it was when Backfetch was turned on. Until there is a new attempt, an old backup is no news.
    private var beforeTurnedOn: Before?

    @ObservationIgnored let backend: any DestinationBackend
    @ObservationIgnored private let mac: any Mac
    @ObservationIgnored private let clock: () -> Date
    /// In seconds. Stands still while the Mac sleeps, like the job.
    @ObservationIgnored private let uptime: () -> TimeInterval
    /// The last sign that the job runs: when it was seen, and the attempt that was the last one then.
    @ObservationIgnored private var sign: (time: TimeInterval, attempt: Date?)
    private var request: Request?
    /// After the user has stopped a backup. That it failed is no news.
    private var stopped: Stopped?

    private struct Stopped {
        /// The start of the last attempt. Nil if a first backup was stopped that only waited: that is no attempt.
        var lastAttempt: Date?
    }

    /// Something that the background job has to do. It only shows in the state after a moment.
    private enum Request {
        case start(Date, lastAttempt: Date?)
        case stop(Date, lastAttempt: Date?)
    }

    init(
        _ saved: SavedDestination, backend: any DestinationBackend, mac: any Mac,
        clock: @escaping () -> Date, uptime: @escaping () -> TimeInterval
    ) {
        id = saved.id
        self.saved = saved
        self.backend = backend
        self.mac = mac
        self.clock = clock
        self.uptime = uptime
        now = clock()
        sign = (uptime(), nil)
    }

    var name: String { saved.name }
    /// See ``LogLocation/name``.
    var nameInLog: String { LogLocation(id: id, saved.destination).name }

    // MARK: Reading the state

    /// Reads the state once.
    func refresh() async {
        var new: State
        do {
            new = .known(try await backend.situation())
        } catch let error as UnreadableStatus {
            new = .unreadable(mac.explain(error))
        } catch is DamagedSettings {
            // The app says so, and takes this off the screen.
            return
        } catch {
            new = .unknown(mac.explain(error))
        }
        // An interrupted read says nothing about the backups.
        guard !Task.isCancelled else { return }
        now = clock()
        state = new
        if isRunning, request == nil { stopped = nil }
        checkRequest()
        checkJob()
        if let old = beforeTurnedOn, let status = state.status, status.lastAttempt != old.attempt {
            beforeTurnedOn = nil
        }
    }

    /// Makes sure that macOS starts the backups there.
    func repairJob() async {
        guard !isRepairing else { return }
        isRepairing = true
        defer { isRepairing = false }
        do {
            try await backend.repairBackgroundJob()
            repairProblem = nil
        } catch is DamagedSettings {
            // The app says so already.
            repairProblem = nil
        } catch {
            repairProblem = mac.explain(error)
        }
    }

    /// Follows the first backup.
    ///
    /// - Parameter jobProblem: why macOS may not start it.
    func setupFinished(jobProblem: Explanation?) {
        repairProblem = jobProblem
        // Finishing setup starts it, and launchd may need a moment.
        if jobProblem == nil { request = .start(clock(), lastAttempt: nil) }
    }

    /// Whether to look often how things are.
    var isWatchedClosely: Bool {
        if case .known(.running) = state { return true }
        return request != nil
    }

    /// Whether what is wrong is no news, because the user knows about it or has just changed something.
    var isQuiet: Bool {
        // A state that cannot be read is news all the same.
        let isOldNews = beforeTurnedOn != nil && jobProblem == nil && state.status != nil
        return isOnlyStopped || isOldNews || switching == .removal
    }

    // MARK: What the user can do

    var canBackUp: Bool {
        if switching != nil { return false }
        switch state {
        // With an unreadable status, only a new backup helps.
        case .known(.idle), .unreadable: return request == nil && !isRepairing
        case .loading, .known, .unknown: return false
        }
    }

    var canStop: Bool { isRunning && request == nil && switching == nil }

    /// Whether a backup is running or waiting for its turn.
    var isRunning: Bool {
        guard case .known(.running) = state else { return false }
        return true
    }

    func backUpNow() async {
        guard canBackUp else { return }
        await ask(.start(clock(), lastAttempt: state.status?.lastAttempt?.start)) {
            try await self.backend.backUpNow()
        }
        // It may have solved that.
        if jobProblem != nil && problem == nil {
            await repairJob()
            await refresh()
        }
    }

    func stop() async {
        guard canStop else { return }
        await ask(.stop(clock(), lastAttempt: state.status?.lastAttempt?.start)) {
            try await self.backend.stop()
        }
    }

    private func ask(_ request: Request, _ action: () async throws -> Void) async {
        problem = nil
        self.request = request
        do {
            try await action()
            await refresh()
        } catch {
            self.request = nil
            problem = mac.explain(error)
        }
    }

    var isTurnedOff: Bool { state.isTurnedOff }

    // MARK: Changes of the whole list

    /// What was the last attempt before a ``Switch``.
    struct Before {
        fileprivate var attempt: Status.Attempt?
        fileprivate var wasRunning: Bool
    }

    /// Call it before one of the changes, and ``end(_:after:worked:)`` after it.
    func begin(_ new: Switch) -> Before {
        problem = nil
        request = nil
        switching = new
        let before = Before(attempt: state.status?.lastAttempt, wasRunning: isRunning)
        if new == .on { beforeTurnedOn = before }
        return before
    }

    /// - Parameter worked: whether nothing went wrong, so that no old problem of the job is left either.
    func end(_ change: Switch, after before: Before, worked: Bool) async {
        if worked {
            repairProblem = nil
            if change == .on { request = .start(clock(), lastAttempt: before.attempt?.start) }
        }
        await refresh()
        if change == .on {
            if isTurnedOff { beforeTurnedOn = nil }
        } else if change == .removal || isTurnedOff {
            noteStop(after: before.attempt?.start, wasRunning: before.wasRunning)
        }
        switching = nil
    }

    // MARK: What became of it

    /// Whether the job has done what it was asked for. If it takes too long, the user hears about it.
    private func checkRequest() {
        switch request {
        case .start(let date, let lastAttempt):
            if isRunning || state.status?.lastAttempt?.start != lastAttempt {
                request = nil
            } else if now.timeIntervalSince(date) > 30 {
                request = nil
                problem = """
                    The backup has not started. Please try again. If that does not help, restart the Mac.
                    """
            }
        case .stop(let date, let lastAttempt):
            if !isRunning {
                request = nil
                noteStop(after: lastAttempt, wasRunning: true)
            } else if now.timeIntervalSince(date) > 90 {
                request = nil
                problem = """
                    The backup has not stopped yet. \(Explanation.noHarm) Try again in a minute, and if that does not \
                    help, restart the Mac.

                    It may be waiting for the disk or for the network.
                    """
            }
        case nil: break
        }
    }

    /// Remembers that the user has ended the last backup, unless it was finished just before.
    private func noteStop(after lastAttempt: Date?, wasRunning: Bool) {
        guard let status = state.status else { return }
        guard let last = status.lastAttempt else {
            if wasRunning { stopped = Stopped(lastAttempt: nil) }
            return
        }
        // After a stop during a later wait, the attempt before it still says how things are.
        if last.start != lastAttempt, last.outcome == .stopped {
            stopped = Stopped(lastAttempt: last.start)
        }
    }

    /// There is always a new attempt, whatever comes of it: after an hour, or later after failures. This allows two
    /// hours more. A backup that waits for its turn is a sign too.
    private func checkJob() {
        if case .known(.idle(let status)) = state, status.lastAttempt?.start == sign.attempt {
            isJobSilent = uptime() - sign.time > Schedule.wait(after: status) + 125 * 60
        } else {
            sign = (uptime(), state.status?.lastAttempt?.start)
            isJobSilent = false
        }
    }

    /// Whether the user has stopped the last backup.
    var wasStopped: Bool {
        guard let stopped, let status = state.status else { return false }
        return status.lastAttempt?.start == stopped.lastAttempt
    }

    /// Whether that is all there is to say. It hides no other problem, or nobody would hear that no backups start any more.
    private var isOnlyStopped: Bool {
        wasStopped && jobProblem == nil && state.status?.hasLastingProblem(now: now) == false
    }

    // MARK: Words

    /// The state as the user should see it, who knows what they have just asked for.
    var shown: State {
        guard case .known(.idle(let status)) = state else { return state }
        if case .start = request { return .known(.running(nil, status)) }
        return isOnlyStopped ? .known(.stopped(status)) : state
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
        case .unreadable, .unknown: return "Needs your attention"
        case .known(let situation):
            // Also if the only problem is that macOS does not start the backups.
            return dog == .needsAttention ? "Needs your attention" : situation.title(now: now)
        }
    }

    /// The state in about three sentences. If it leaves something out, ``detailsTitle`` leads to that.
    var text: String { mac.short(shown.words(now: now, after: jobProblem)) }

    /// Everything that is known, except for the technical reasons.
    var details: String {
        let words =
            switch shown {
            case .known(let situation): situation.details(now: now)
            case .unreadable(let why): why.words
            case .unknown(let why): DestinationModel.State.unknown(why.words)
            case .loading: text
            }
        return mac.short([jobProblem?.words, words].compactMap { $0 }.joined(separator: " "))
    }

    /// The words of restic and macOS about what is wrong now, for whoever wants to see them.
    var technicalDetails: String? {
        let reason =
            switch state {
            case .unreadable(let why), .unknown(let why): why.details
            case .loading, .known: state.status?.details
            }
        let all = [jobProblem?.details, reason].compactMap { $0 }
        return all.isEmpty ? nil : mac.short(all.joined(separator: "\n"))
    }

    /// The most important problem in a line of a list, or nil if there is none.
    var problemTitle: String? {
        guard needsAttention || isDamaged else { return nil }
        if let title = state.status?.problemTitle(now: now) { return title }
        return jobProblem == nil ? title : "Backups do not start"
    }

    /// What is going on, or else when the last complete backup was, in a line of a list.
    var stateTitle: String {
        guard request == nil, switching == nil, case .known(let situation) = shown,
            let status = situation.status
        else { return title }
        let last = status.lastCompleteText(now: now)
        switch situation {
        case .running: return situation.title(now: now)
        case .stopped: return "Stopped. \(last)"
        case .idle where isWaiting(.waitingForDisk): return "Not connected. \(last)"
        case .idle where isWaiting(.waitingForWiFi): return "\(situation.title(now: now)). \(last)"
        case .idle, .turnedOff, .notSetUp: return last
        }
    }

    /// The whole message, for a question to somebody else.
    var message: String {
        let technical = [technicalDetails, problem?.details].compactMap { $0 }
        return Explanation(
            [details, problem?.words].compactMap { $0 }.joined(separator: " "),
            details: technical.isEmpty ? nil : technical.joined(separator: "\n")
        ).full
    }

    var isDamaged: Bool { state.status?.damage != nil }

    /// - Parameter outcome: what for.
    func isWaiting(_ outcome: Status.Outcome) -> Bool {
        state.status?.lastAttempt?.outcome == outcome
    }

    /// Whether something is wrong, also while a backup runs.
    var needsAttention: Bool { jobProblem != nil || shown.needsAttention(now: now) }

    /// Only if the last backup was complete and nothing else is wrong or going on.
    var isBackedUp: Bool {
        guard !needsAttention, switching == nil, case .known(.idle(let status)) = shown,
            case .complete = status.lastAttempt?.outcome
        else { return false }
        return true
    }

    /// The button for the window with the details. Nil if there is nothing in it that the menu does not say.
    var detailsTitle: String? {
        if hasMissedFiles && !isDamaged { return "Show Missed Files…" }
        return isDamaged || hasMore ? "Show Details…" : nil
    }

    /// Whether the ``text`` leaves something out.
    var hasMore: Bool { details != text || (needsAttention && technicalDetails != nil) }

    /// Whether something else is wrong than what the last backup missed.
    private var hasOtherProblem: Bool {
        isDamaged || jobProblem != nil || state.status?.isTidyUpFailing == true
    }

    /// What stands above the list of missed files.
    var missedFilesText: String {
        guard case .incomplete(let missed) = state.status?.lastTry?.outcome else { return "" }
        // The number, because nobody can tell from a long list.
        let number = missed.count.inEnglish
        let files = missed.count == 1 ? "file or folder was" : "files or folders were"
        let last = state.status.map { "\n\n\($0.lastCompleteText(now: now))." } ?? ""
        // With damage, no backup can be relied on.
        // It says nothing about all other files: restic does not name everything that goes wrong.
        let others =
            hasOtherProblem
            ? "\(details.replacing(Status.whereMissedFilesAre, with: ""))\n\n" : ""
        return """
            \(others)\(number) \(files) not backed up properly. Backfetch tries again with the next backup. If one can never be backed up, you can \
            leave it out, and Backfetch no longer warns you about it.\(hasOtherProblem ? "" : last)
            """
    }

    /// What the dog does because of it.
    var dog: Situation.Dog {
        switch shown {
        case .loading: .checking
        case .unreadable, .unknown: .needsAttention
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

    /// How far the backup is, in a sentence. Nil if none is running, or if it waits for its turn.
    var progressWords: String? {
        guard case .known(let situation) = state else { return nil }
        return situation.progressWords
    }

    /// Whether the last backup missed something, even if it is not known what.
    var hasMissedFiles: Bool {
        guard case .incomplete = state.status?.lastTry?.outcome else { return false }
        return true
    }
}

extension DestinationModel.State {
    /// The lasting status, if it is known.
    var status: Status? {
        guard case .known(let situation) = self else { return nil }
        return situation.status
    }

    var isTurnedOff: Bool {
        guard case .known(.turnedOff) = self else { return false }
        return true
    }

    func needsAttention(now: Date) -> Bool {
        switch self {
        case .loading: false
        case .unreadable, .unknown: true
        case .known(let situation): situation.needsAttention(now: now)
        }
    }

    /// About three sentences.
    ///
    /// - Parameter problem: something else that is wrong, which comes first. Then this is even shorter.
    func words(now: Date, after problem: Explanation? = nil) -> String {
        let words =
            switch self {
            case .loading: "Looking at your backups."
            case .unreadable(let why): why.brief
            case .unknown(let why): Self.unknown(why.brief)
            case .known(let situation): situation.words(now: now)
            }
        guard let problem else { return words }
        if case .known(.idle(let status)) = self, let title = status.problemTitle(now: now) {
            return "\(problem.brief) \(title)."
        }
        return "\(problem.brief) \(words)"
    }

    fileprivate static func unknown(_ why: String) -> String {
        "Backfetch cannot read how your last backups went. \(why)"
    }
}

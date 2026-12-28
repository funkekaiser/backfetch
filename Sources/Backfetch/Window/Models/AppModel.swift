import BackfetchCore
import Foundation
import Observation

/// What the menu shows. Reads the situation again and again, and everything on the screen follows it.
@MainActor @Observable
final class AppModel {
    /// What is known about the backups.
    enum State: Equatable {
        /// Not read yet.
        case loading
        case known(Situation)
        /// The settings or the status cannot be read, and why.
        case unreadable(String)
        /// The way out is to set up Backfetch again.
        case damagedSettings
    }

    private(set) var state = State.loading
    /// When the state was read. "2 hours ago" refers to it.
    private(set) var now: Date
    /// Why the last thing that the user asked for did not work.
    private(set) var problem: String?
    /// Why macOS may not start the backups. Stays until it is solved.
    private(set) var jobProblem: String?
    private var isRepairing = false
    /// Whether the message was copied since the menu was opened.
    private(set) var hasCopied = false
    /// False if macOS does not show our notifications.
    private(set) var mayNotify = true
    /// Whether the menu asks if it should really quit.
    var isAskingToQuit = false

    @ObservationIgnored let backend: any Backend
    @ObservationIgnored let mac: any Mac
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var notices = NoticeSchedule()
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var isMenuOpen = false
    private var request: Request?

    /// Something that the background job has to do. It only shows in the state after a moment.
    private enum Request {
        case start(Date, lastAttempt: Date?)
        case stop(Date)
    }

    init(backend: any Backend, mac: any Mac, clock: @escaping () -> Date = Date.init) {
        self.backend = backend
        self.mac = mac
        self.clock = clock
        now = clock()
    }

    // MARK: Reading the state

    /// Reads the state now and from then on.
    func watch() {
        watching?.cancel()
        watching = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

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
        } catch is DamagedSettings {
            new = .damagedSettings
        } catch {
            new = .unreadable(words(for: error))
        }
        let mayNotify = await mac.mayNotify()
        // An interrupted read says nothing about the backups.
        guard !Task.isCancelled else { return }
        now = clock()
        state = new
        self.mayNotify = mayNotify
        checkRequest()
        guard mayNotify else {
            // Nothing is shown now, so everything is new once notifications are on.
            notices = NoticeSchedule()
            return
        }
        if let notice = notices.notice(for: new, jobProblem: jobProblem, now: now) {
            await mac.notify(notice)
        }
    }

    /// Makes sure that macOS starts the backups. Call it each time the app is opened.
    func repairJob() async {
        guard !isRepairing else { return }
        isRepairing = true
        defer { isRepairing = false }
        do {
            try await backend.repairBackgroundJob()
            jobProblem = nil
        } catch is DamagedSettings {
            // The state says so already.
            jobProblem = nil
        } catch {
            jobProblem = words(for: error)
        }
        await refresh()
    }

    /// Follows the first backup.
    ///
    /// - Parameter jobProblem: why macOS may not start it.
    func setupFinished(jobProblem: String?) async {
        self.jobProblem = jobProblem
        await refresh()
        watch()
    }

    // MARK: What the user can do

    var canBackUp: Bool {
        guard case .known(.idle) = state else { return false }
        return request == nil && !isRepairing
    }

    var canStop: Bool {
        guard case .known(.running) = state else { return false }
        return request == nil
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
        await ask(.stop(clock())) { try await self.backend.stop() }
    }

    /// Copies what the menu says, for example for a question to somebody else.
    func copyMessage() {
        mac.copy([text, problem].compactMap { $0 }.joined(separator: " "), isSecret: false)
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
            problem = words(for: error)
        }
    }

    /// Whether the job has done what it was asked for. If it takes too long, the user hears about it.
    private func checkRequest() {
        let isRunning = if case .known(.running) = state { true } else { false }
        switch request {
        case .start(let date, let lastAttempt):
            if isRunning || state.status?.lastAttempt?.start != lastAttempt {
                request = nil
            } else if now.timeIntervalSince(date) > 30 {
                request = nil
                problem = "The backup has not started. Please try again."
            }
        case .stop(let date):
            if !isRunning {
                request = nil
            } else if now.timeIntervalSince(date) > 90 {
                request = nil
                problem = "The backup is still running. Please try again."
            }
        case nil: break
        }
    }

    // MARK: Words

    /// The state in very few words.
    var title: String {
        switch request {
        case .start: return "Starting"
        case .stop: return "Stopping"
        case nil: break
        }
        switch state {
        case .loading: return "One moment"
        case .known(.notSetUp): return "Not set up yet"
        case .unreadable, .damagedSettings, .known: break
        }
        switch dog {
        case .backingUp: return "Backing up"
        case .checking: return "Checking and tidying up"
        case .needsAttention: return "Needs your attention"
        case .asleep:
            if case .waitingForDisk = state.status?.lastAttempt?.outcome {
                return "Waiting for the backup disk"
            }
            return "Backed up"
        }
    }

    /// The state in a few sentences.
    var text: String {
        [jobProblem, state.words(now: now)].compactMap { $0 }.joined(separator: " ")
    }

    /// Whether something is wrong, also while a backup runs.
    var needsAttention: Bool { jobProblem != nil || state.needsAttention(now: now) }

    /// Whether the way on is to set up Backfetch.
    var needsSetup: Bool { state == .known(.notSetUp) || state == .damagedSettings }

    /// What stands above the list of missed files.
    var missedFilesText: String {
        // With damage, no backup can be relied on.
        let others = state.status?.damage == nil ? "Everything else is backed up." : text
        return """
            \(others) Backfetch tries these again with the next backup. If one can never be backed up, you can \
            leave it out, and Backfetch no longer warns you about it.
            """
    }

    /// What the menu says before it quits.
    func quitText(isRestoring: Bool) -> String {
        if needsSetup { return "Nothing is being backed up until you set up Backfetch." }
        let backups = """
            Your backups go on in the background. But nobody warns you if one fails, until you open Backfetch \
            again.
            """
        return isRestoring
            ? "A restore is still running. If you quit now, files may be missing from it. \(backups)"
            : backups
    }

    /// What the dog in the menu bar does.
    var dog: Situation.Dog {
        switch state {
        case .loading: .checking
        case .unreadable, .damagedSettings: .needsAttention
        case .known(let situation):
            switch situation.dog(now: now) {
            case .asleep where jobProblem != nil: .needsAttention
            case let dog: dog
            }
        }
    }

    /// What the menu bar icon says to VoiceOver.
    var iconLabel: String { "Backfetch: \(title)" }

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
        switch self {
        case .known(.idle(let status)), .known(.running(_, let status)): status
        case .loading, .unreadable, .damagedSettings, .known(.notSetUp): nil
        }
    }

    func needsAttention(now: Date) -> Bool {
        switch self {
        case .loading: false
        case .unreadable, .damagedSettings, .known(.notSetUp): true
        case .known(.idle(let status)): status.needsAttention(now: now)
        case .known(.running(_, let status)):
            // Nothing is wrong yet while the very first backup runs.
            status.lastAttempt != nil && status.needsAttention(now: now)
        }
    }

    func words(now: Date) -> String {
        switch self {
        case .loading: "Looking at your backups."
        case .unreadable(let reason): "Backfetch cannot tell how your backups are. \(reason)"
        case .damagedSettings: DamagedSettings().description
        case .known(.notSetUp): "Choose where your backups go, and Backfetch does the rest."
        case .known(let situation): situation.words(now: now)
        }
    }
}

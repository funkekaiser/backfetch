import BackfetchCore
import Foundation
import Observation

/// What the app shows about Backfetch as a whole. Reads the settings and how things are at each destination again and
/// again, and everything on the screen follows it.
@MainActor @Observable
final class AppModel {
    /// What is known about the settings.
    enum State: Equatable {
        /// Not read yet.
        case loading
        case notSetUp
        /// The list of destinations is known. It can be empty.
        case known
        /// They cannot be read, and why. The list stays as it was.
        case unreadable(Explanation)
        /// The way out is to set up Backfetch again.
        case damaged(DamagedSettings)
    }

    private(set) var state = State.loading
    /// The oldest first.
    private(set) var destinations: [DestinationModel] = []
    /// As last read.
    private(set) var settings: BackupSettings?
    /// When the state was read.
    private(set) var now: Date
    /// Why the last thing that the user asked for did not work, if it was about all destinations.
    private(set) var problem: Explanation?
    /// Why macOS may not do what concerns all destinations. Stays until it is solved.
    private var repairProblem: Explanation?
    private var isRepairing = false
    /// Whether Backfetch is just being turned on or off.
    private(set) var switching: DestinationModel.Switch?
    /// Whether the message was copied since the menu was opened.
    private(set) var hasCopied = false
    /// False if macOS does not show our notifications.
    private(set) var mayNotify = true
    /// Whether the menu asks if it should really quit.
    var isAskingToQuit = false {
        didSet { if !isAskingToQuit { ejectProblem = nil } }
    }
    /// Which program keeps the app from ejecting the backups before it quits.
    private(set) var ejectProblem: String?
    private(set) var isEjecting = false
    @ObservationIgnored private var hasCancelledQuitting = false
    /// How often the settings were read, and which time is on the screen.
    @ObservationIgnored private var reads = (begun: 0, shown: 0)
    /// What the restore window shows. Here, because a restore goes on when that window is closed.
    let restore: RestoreChoice
    /// The backups that are shown in Finder. They stay there when its window is closed.
    let browse: BrowseModel
    private let sheetQuestion: SheetQuestion

    @ObservationIgnored let backend: any Backend
    @ObservationIgnored let mac: any Mac
    @ObservationIgnored private let clock: () -> Date
    /// In seconds. Stands still while the Mac sleeps, like the jobs.
    @ObservationIgnored private let uptime: () -> TimeInterval
    @ObservationIgnored private var nextRepair: TimeInterval = 0
    @ObservationIgnored private var notices = NoticeSchedule()
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var isMenuOpen = false

    init(
        backend: any Backend, mac: any Mac, clock: @escaping () -> Date = Date.init,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.backend = backend
        self.mac = mac
        self.clock = clock
        self.uptime = uptime
        restore = RestoreChoice(mac: mac)
        browse = BrowseModel(mac: mac)
        sheetQuestion = SheetQuestion(backend: backend, mac: mac, clock: clock)
        now = clock()
    }

    // MARK: Reading the state

    /// Reads the state now and from then on. Once an hour, it also makes sure that macOS starts the backups.
    func watch() {
        watching?.cancel()
        watching = Task {
            while !Task.isCancelled {
                // Not in this task, which ends when the menu opens.
                if uptime() >= nextRepair { Task { await repairJobs() } }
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
        isMenuOpen || destinations.contains(where: \.isWatchedClosely) ? .seconds(2) : .seconds(10)
    }

    /// Call it when the menu opens or closes.
    func menuChanged(isOpen: Bool) {
        isMenuOpen = isOpen
        if isOpen {
            watch()
        } else {
            // Not when it opens: what went wrong while it was closed has not been seen yet.
            problem = nil
            for destination in destinations { destination.problem = nil }
            isAskingToQuit = false
            hasCopied = false
        }
    }

    /// Reads everything once, and notifies if there is reason to.
    func refresh() async {
        await readSettings()
        // Without the settings, nothing new can be known about any of them, and only that is said.
        if !isUnreadable { for destination in destinations { await destination.refresh() } }
        let mayNotify = await mac.mayNotify()
        // An interrupted read says nothing about the backups.
        guard !Task.isCancelled else { return }
        now = clock()
        self.mayNotify = mayNotify
        guard mayNotify else {
            // Nothing is shown now, so everything is new once notifications are on.
            notices = NoticeSchedule()
            return
        }
        if var notice = notices.notice(for: subjects, now: now) {
            notice.text = mac.short(notice.text)
            await mac.notify(notice)
        }
    }

    private func readSettings() async {
        let new: State
        var settings: BackupSettings?
        reads.begun += 1
        let read = reads.begun
        do {
            settings = try await backend.settings()
            new = settings == nil ? .notSetUp : .known
        } catch let error as DamagedSettings {
            new = .damaged(error)
        } catch {
            new = .unreadable(mac.explain(error))
        }
        var backends: [any DestinationBackend] = []
        for saved in settings?.destinations ?? [] {
            backends.append(await backend.destination(saved.id))
        }
        // One that began earlier may not know the last change yet.
        guard !Task.isCancelled, read > reads.shown else { return }
        reads.shown = read
        if state != new { state = new }
        // They are only gone if the settings say so.
        if case .unreadable = new { return }
        show(settings, backends)
    }

    /// Without any wait, or two reads at the same time could make two models of one destination. Only changes what is
    /// different, because everything on the screen that depends on it is drawn again.
    private func show(_ new: BackupSettings?, _ backends: [any DestinationBackend]) {
        if settings != new { settings = new }
        let saved = new?.destinations ?? []
        for destination in destinations {
            guard let entry = new?[id: destination.id] else {
                // Damaged settings must not hide the result of a restore, which is nowhere else.
                if !restore.hasWork { restore.forget(destination.id) }
                continue
            }
            if destination.saved != entry { destination.saved = entry }
        }
        guard saved.map(\.id) != destinations.map(\.id) else { return }
        destinations = zip(saved, backends).map { entry, backend in
            destinations.first { $0.id == entry.id }
                ?? DestinationModel(entry, backend: backend, mac: mac, clock: clock, uptime: uptime)
        }
    }

    private var isUnreadable: Bool { if case .unreadable = state { true } else { false } }

    /// What there can be notifications about.
    private var subjects: [NoticeSchedule.Subject] {
        var subjects: [NoticeSchedule.Subject] = []
        switch state {
        case .damaged(let damage): subjects = [.init(.damagedSettings, Explanation(damage).brief)]
        case .unreadable: subjects = [.init(.unreadable, sharedProblem?.brief ?? "")]
        case .loading, .notSetUp, .known:
            if let sharedProblem { subjects = [.init(.jobProblem, sharedProblem.brief)] }
        }
        return subjects
            + destinations.map { destination in
                .init(
                    id: destination.id, name: hasSeveral ? destination.name : nil,
                    state: destination.isQuiet ? nil : destination.shown,
                    jobProblem: destination.jobProblem == sharedProblem
                        ? nil : destination.jobProblem,
                    wasStoppedByUser: destination.wasStopped, now: now)
            }
    }

    /// Makes sure that macOS starts the backups to every destination. Whatever is wrong with one of them does not keep
    /// the others from it.
    func repairJobs() async {
        guard !isRepairing else { return }
        isRepairing = true
        nextRepair = uptime() + 60 * 60
        defer { isRepairing = false }
        if state == .loading { await readSettings() }
        do {
            try await backend.repairSharedParts()
            repairProblem = nil
        } catch is DamagedSettings {
            // The state says so already.
            repairProblem = nil
        } catch {
            repairProblem = mac.explain(error)
        }
        for destination in destinations { await destination.repairJob() }
        await refresh()
    }

    // MARK: The list

    /// Whether the names of the destinations are needed to tell them apart.
    var hasSeveral: Bool { destinations.count > 1 }

    /// The only one there is.
    var only: DestinationModel? { hasSeveral ? nil : destinations.first }

    /// The user has removed all of them.
    var isEmpty: Bool { state == .known && destinations.isEmpty }

    /// Whether the way on is to set up Backfetch.
    var needsSetup: Bool {
        switch state {
        case .notSetUp, .damaged: true
        case .loading, .known, .unreadable: false
        }
    }

    /// Whether there are settings that are of no use.
    var isDamaged: Bool { if case .damaged = state { true } else { false } }

    /// Whether another destination can be added now. Its backups would not start while Backfetch is turned off.
    var canAdd: Bool { switching == nil && !isTurnedOff }

    /// Follows the first backup to a new destination.
    ///
    /// - Parameters:
    ///   - id: of the new one.
    ///   - jobProblem: why macOS may not start it.
    func added(_ id: UUID, jobProblem: Explanation?) async {
        await readSettings()
        destinations.first { $0.id == id }?.setupFinished(jobProblem: jobProblem)
        await refresh()
        watch()
    }

    /// Not while files from there are being restored, or before the user has seen what became of that.
    func canRemove(_ destination: DestinationModel) -> Bool {
        switching == nil && destination.switching == nil
            && !(restore.source === destination && restore.isOccupied)
    }

    /// What the button for that says next to the pointer.
    func removeHelp(_ destination: DestinationModel?) -> String {
        if let destination, restore.source === destination, restore.isOccupied {
            return restore.isRunning
                ? "Files are being restored from this location, so it cannot be removed now"
                : "You have not seen the result of the last restore from this location. Open “Restore” in the menu first"
        }
        return "Remove the selected backup location"
    }

    /// Ends the backups to this destination and takes it off the list. Can take a minute, because a running backup is
    /// stopped first.
    func remove(_ destination: DestinationModel) async {
        guard canRemove(destination) else { return }
        let before = destination.begin(.removal)
        // Its login and its folder go, so no restore may begin from there meanwhile.
        restore.forget(destination.id)
        var problem: Explanation?
        do {
            // First, so that nothing has changed yet if a program still uses them.
            try await browse.eject(destination.id)
            try await backend.remove(destination.id)
        } catch {
            problem = mac.explain(error)
        }
        await refresh()
        await destination.end(.removal, after: before, worked: problem == nil)
        destination.problem = problem
    }

    // MARK: Turning off and on

    var isTurnedOff: Bool { !destinations.isEmpty && settings?.isTurnedOff == true }

    /// Whether there is something to turn off.
    var canTurnOff: Bool {
        state == .known && !destinations.isEmpty && !isTurnedOff && switching == nil
    }

    /// Ends all backups until ``turnOn()``. Can take a minute, because a running backup is stopped first.
    func turnOff() async {
        guard canTurnOff else { return }
        await change(.off) { try await self.backend.turnOff() }
    }

    /// Goes on with the same settings, and with a backup to every destination.
    func turnOn() async {
        guard isTurnedOff, switching == nil else { return }
        await change(.on) { try await self.backend.turnOn() }
    }

    private func change(
        _ new: DestinationModel.Switch, _ action: () async throws -> Void
    ) async {
        problem = nil
        switching = new
        let changed = destinations.map { (model: $0, before: $0.begin(new)) }
        var failure: Explanation?
        do {
            try await action()
            repairProblem = nil
        } catch {
            failure = mac.explain(error)
        }
        await readSettings()
        if let failure {
            // If the choice was saved, the hourly repair does the rest, and this stays on the screen until then.
            if isTurnedOff == (new == .off) { repairProblem = failure } else { problem = failure }
        }
        for (model, before) in changed {
            await model.end(new, after: before, worked: failure == nil)
        }
        switching = nil
        await refresh()
    }

    /// Opens the log, which the user can then read or send to somebody.
    func showLog() async {
        problem = nil
        do { mac.openDocument(try await backend.logFile()) } catch { problem = mac.explain(error) }
    }

    // MARK: Backups

    var canBackUp: Bool { state == .known && destinations.contains(where: \.canBackUp) }

    /// Backs up to all destinations, one after the other.
    func backUpNow() async {
        for destination in destinations { await destination.backUpNow() }
        // It may have solved that.
        if repairProblem != nil { await repairJobs() }
    }

    // MARK: The recovery sheets

    /// Nothing else is wrong. The question can wait, a problem cannot. Whoever has turned Backfetch off is not asked
    /// anything until it is on again.
    private var isCalm: Bool {
        state == .known && !destinations.isEmpty && !isTurnedOff && !needsAttention
            && problem == nil
            && destinations.allSatisfy {
                $0.state.status != nil && !$0.isTurnedOff && $0.problem == nil
            }
    }

    /// Whether the menu asks if the recovery sheets are still there.
    var asksAboutSheet: Bool { isCalm && sheetQuestion.isDue }

    /// After ``refresh()``, which notifies about problems.
    func lookAtSheetQuestion() async {
        if isCalm { await sheetQuestion.look(mayNotify: mayNotify, sheets: destinations.count) }
    }

    /// The user still has them.
    func confirmSheet() async {
        do { try await sheetQuestion.confirm() } catch { problem = mac.explain(error) }
    }

    // MARK: Restoring

    /// Whether there is something to restore from. Before setup, that is only what was opened there.
    var canOpenRestore: Bool { !destinations.isEmpty || restore.isRunning || restore.hasWork }

    /// What stands in the restore window after a restore on a new Mac. Nil if Backfetch is set up here.
    var setupReminder: String? {
        if isEmpty {
            return "This Mac is not being backed up yet. Add a backup location in the menu."
        }
        guard needsSetup else { return nil }
        return """
            This Mac is not being backed up yet. Set up Backfetch in its menu. If you had several backup locations, \
            add each of them again, with a new folder.
            """
    }

    // MARK: Words

    /// What is wrong with Backfetch as a whole.
    var sharedProblem: Explanation? {
        switch state {
        case .damaged(let damage): Explanation(damage)
        case .unreadable(let why):
            Explanation("Backfetch cannot read its settings. \(why.words)", details: why.details)
        case .loading, .notSetUp, .known: repairProblem
        }
    }

    /// Whether something is wrong, also while a backup runs.
    var needsAttention: Bool {
        sharedProblem != nil || destinations.contains(where: \.needsAttention)
    }

    /// Whether nothing is being backed up, by choice.
    var isDimmed: Bool { (isTurnedOff || isEmpty) && !needsAttention }

    /// What the dog in the menu bar does. It never hides a problem of one destination behind what goes on in another.
    var dog: Situation.Dog {
        if state == .loading { return .checking }
        if sharedProblem != nil, only?.isRunning != true { return .needsAttention }
        let dogs = destinations.map(\.dog)
        return [.needsAttention, .checking, .backingUp].first(where: dogs.contains) ?? .asleep
    }

    /// What the menu bar icon says to VoiceOver, and next to the pointer.
    var iconLabel: String {
        let bad = hasSeveral && dog == .needsAttention ? text : nil
        return "Backfetch: \([title, bad].compactMap { $0 }.joined(separator: ". "))"
    }

    /// How things are, in very few words. Only "Backed up" if that is true for all destinations. Otherwise this or
    /// ``text`` names those that are meant.
    var title: String {
        switch state {
        case .loading: return "One moment"
        case .notSetUp: return "Not set up yet"
        case .unreadable, .damaged: return "Needs your attention"
        case .known: break
        }
        switch switching {
        case .on: return "Turning on"
        case .off: return "Turning off"
        case .removal, nil: break
        }
        if dog == .needsAttention, sharedProblem != nil { return "Needs your attention" }
        if let only { return only.title }
        if destinations.isEmpty { return "No backup location" }
        return titleForSeveral
    }

    private var titleForSeveral: String {
        if destinations.contains(where: { $0.state == .loading }) { return "One moment" }
        // The text says where. Names can be too long for this next to the sign.
        if dog == .needsAttention { return "Needs your attention" }
        if isTurnedOff { return "Turned off" }
        let removed = names { $0.switching == .removal }
        if !removed.isEmpty { return "Removing \(quoted(removed))" }
        let checking = names { $0.dog == .checking }
        if let one = checking.first { return "Checking and tidying up “\(one)”" }
        let running = names { $0.dog == .backingUp }
        if running.count > 1 { return "Starting backups" }
        if let one = running.first { return "Backing up to “\(one)”" }
        // Nothing is wrong, but these are not backed up either.
        let waiting = names(\.isRunning)
        if let one = waiting.first { return "“\(one)” waits for its turn" }
        let stopped = names { if case .known(.stopped) = $0.shown { true } else { false } }
        if !stopped.isEmpty { return "Backup to \(short(stopped)) stopped" }
        if isOnlyWaitingForWiFi { return "Waiting for Wi-Fi" }
        let others = names { !$0.isBackedUp }
        return others.isEmpty ? "Backed up" : "Waiting for \(short(others))"
    }

    /// Whether nothing else keeps any of the destinations from being backed up.
    private var isOnlyWaitingForWiFi: Bool {
        let others = destinations.filter { !$0.isBackedUp }
        return !others.isEmpty && others.allSatisfy { $0.isWaiting(.waitingForWiFi) }
    }

    /// All of them if that is short enough for a title.
    private func short(_ names: [String]) -> String {
        names.count > 2 ? "\(names.count) locations" : quoted(names)
    }

    private func names(_ isMeant: (DestinationModel) -> Bool) -> [String] {
        destinations.filter(isMeant).map(\.name)
    }

    /// How things are, in a few sentences. With several destinations, each says the rest itself.
    var text: String {
        switch state {
        case .loading: return "Looking at your backups."
        case .notSetUp:
            return [sharedProblem?.brief, Situation.notSetUp.words(now: now)].compactMap { $0 }
                .joined(separator: " ")
        case .unreadable, .damaged: return sharedProblem?.brief ?? ""
        case .known: break
        }
        if let only {
            // It can be the same problem.
            let shared = only.jobProblem == sharedProblem ? nil : sharedProblem
            return [shared?.brief, only.text].compactMap { $0 }.joined(separator: " ")
        }
        if destinations.isEmpty {
            let empty =
                "Nothing is being backed up, because there is no backup location. The backups that you have stay where they are."
            return [sharedProblem?.brief, empty].compactMap { $0 }.joined(separator: " ")
        }
        if let sharedProblem { return sharedProblem.brief }
        if isTurnedOff {
            return
                "No backups are being made, because you turned Backfetch off. Your stored backups stay where they are."
        }
        let bad = names { $0.dog == .needsAttention }
        if !bad.isEmpty {
            let problem = "There is a problem with \(quoted(bad))."
            let running = names { $0.progressWords != nil }
            return running.isEmpty
                ? problem : "\(problem) Backing up to \(quoted(running)) at the moment."
        }
        if let words = destinations.lazy.compactMap(\.progressWords).first { return words }
        if isOnlyWaitingForWiFi { return Status.waitingForWiFi }
        let count = destinations.count { $0.isBackedUp }
        if count == destinations.count {
            return "The last backup to each of your \(count) locations was complete."
        }
        if count == 0 { return "See below how each location is." }
        return
            "\(count) of your \(destinations.count) locations \(count == 1 ? "is" : "are") backed up."
    }

    /// What the ``text`` leaves out about Backfetch as a whole. There is no window for it. Nil if a destination has the
    /// same problem, because its window says all.
    var moreAboutSharedProblem: String? {
        guard only?.jobProblem != sharedProblem else { return nil }
        return sharedProblem?.more.map(mac.short)
    }

    /// How much of the running backup is done, from 0 to 1, or nil if that is not known.
    var progress: Double? { destinations.lazy.compactMap(\.progress).first }

    /// Whether there is a message that can be copied.
    var canCopy: Bool {
        needsAttention && !needsSetup || problem != nil
            || destinations.contains { $0.problem != nil }
    }

    /// Copies everything that is wrong, for example for a question to somebody else.
    func copyMessage() {
        var parts = [sharedProblem?.full].compactMap { $0 }
        if let only {
            if only.jobProblem == sharedProblem { parts = [] }
            parts.append(only.message)
        } else {
            for destination in destinations
            where destination.needsAttention || destination.problem != nil {
                parts.append("\(destination.name): \(destination.message)")
            }
        }
        if let problem { parts.append(problem.full) }
        mac.copy(mac.short(parts.joined(separator: hasSeveral ? "\n" : " ")), isSecret: false)
        hasCopied = true
    }

    // MARK: Quitting

    /// Ejects the backups that are shown in Finder. Returns whether the app can quit now. If a program still uses them, it
    /// says so the first time and asks again, and the second time removes them all the same.
    func prepareToQuit() async -> Bool {
        guard !isEjecting else { return false }
        isEjecting = true
        hasCancelledQuitting = false
        defer { isEjecting = false }
        if ejectProblem != nil {
            await browse.removeAll()
            return !hasCancelledQuitting
        }
        do {
            try await browse.ejectAll()
            return !hasCancelledQuitting
        } catch {
            if hasCancelledQuitting { return false }
            // The menu can have been closed meanwhile.
            isAskingToQuit = true
            ejectProblem = (error as? BackupsInUse)?.event ?? mac.explain(error).words
            return false
        }
    }

    /// Works at any time, also while the backups are being ejected.
    func cancelQuitting() {
        hasCancelledQuitting = true
        isAskingToQuit = false
    }

    /// Whether macOS may not start the backups, to one location or to all of them.
    private var mayNotStart: Bool {
        sharedProblem != nil || destinations.contains { $0.jobProblem != nil }
    }

    /// What the menu says before it quits.
    var quitText: String {
        let backups =
            isTurnedOff
            ? "Backfetch is turned off, so nothing is being backed up. To turn it on, open it again."
            : needsSetup
                ? "Nothing is being backed up until you set up Backfetch."
                : isEmpty
                    ? "Nothing is being backed up until you add a backup location."
                    : mayNotStart
                        ? "Your backups may not start at the moment. The menu says why. If you quit, nobody warns you until you open Backfetch again."
                        : """
                        Your backups go on in the background. But nobody warns you if one fails, until you open Backfetch \
                        again.
                        """
        let volumes = browse.volumeNames
        return [
            restore.isRunning
                ? "A restore is still running. If you quit now, it stays unfinished." : nil,
            restore.hasUnseenResult
                ? "You have not seen the result of your last restore. To see it, cancel and open “Restore” in this menu."
                : nil,
            volumes.isEmpty
                ? nil
                : "\(quoted(volumes)) \(volumes.count == 1 ? "is" : "are") ejected from Finder.",
            backups,
        ].compactMap { $0 }.joined(separator: " ")
    }
}

import BackfetchCore
import Foundation
import Observation

/// The steps of setup, one after the other. The first backup starts in the last one, once the user has shown
/// that the printed sheet is there.
@MainActor @Observable
final class SetupModel {
    /// In this order.
    enum Step: Int, CaseIterable {
        case destination
        case files
        case folders
        /// For a server or cloud storage, the size limit. For a disk, whether everything fits on it. If so, setup goes on
        /// by itself.
        case space
        case sheet
        case check
        case done
    }

    /// Where the backups go.
    enum Kind: CaseIterable {
        case disk
        case server
        case s3
    }

    private(set) var step = Step.destination
    /// The name of the window.
    let title: String
    /// Whether there were settings that are damaged, so that other destinations are lost from the list.
    let isAfterDamage: Bool
    /// Whether there is another destination already.
    let isFurther: Bool
    /// What is backed up is the same for all destinations, so it is only asked if it is not saved yet.
    private let asksForFiles: Bool
    /// Those of this setup.
    var steps: [Step] {
        Step.allCases.filter { step in
            switch step {
            case .files, .folders: asksForFiles
            case .destination, .space, .sheet, .check, .done: true
            }
        }
    }
    /// Whether something is going on that takes a moment.
    private(set) var isBusy = false
    /// Whether that is macOS asking about the folders.
    private(set) var isAskingForFolders = false
    /// Whether that is adding up the size of the files.
    private(set) var isMeasuring = false
    private(set) var problem: Explanation?

    // MARK: What the user enters

    var kind = Kind.disk { didSet { problem = nil } }
    /// The disk that the user has chosen, or a folder on it.
    private(set) var place: URL?
    /// The new folder in that place.
    var folderName = "Backfetch" { didSet { problem = nil } }
    var server = ServerForm() {
        // What was confirmed was the key of another server.
        didSet { if server.address != oldValue.address { sshKeys = nil } }
    }
    private(set) var sshKeys: SSHKeys? { didSet { isServerConfirmed = false } }
    /// Whether the user has added our key and compared the fingerprint.
    var isServerConfirmed = false
    var s3 = S3Form()
    /// What is backed up.
    private(set) var selection = Selection()
    /// Whether ``selection`` has what an earlier setup has saved, if there is anything.
    private var hasEarlierChoice = false
    /// What is left out at the other destinations already, which only the settings can change.
    private var leftOutBefore: [String] = []
    /// What macOS said about the folders, or nil before it was asked.
    private(set) var access: [FolderAccess]?
    /// The files as they were measured last.
    private var measured: FilesSize?
    /// How many bytes of backups fit on the disk, or nil if that is not known.
    private(set) var room: Int64?
    /// How much space the backups may use.
    var sizeLimit = SizeLimitForm()
    /// The sheet with the key. Only here while it is on the screen.
    private(set) var sheet: RecoverySheet?
    /// The numbers of the groups to type in.
    private(set) var groups: [Int] = []
    /// The other groups of the key, by their number. They show where the missing ones belong.
    private(set) var shownGroups: [Int: String] = [:]
    /// What was typed, by the number of the group.
    var typed: [Int: String] = [:]
    /// Whether the first step opens backups that exist, to restore from them, instead of beginning new ones.
    private(set) var opensExisting = false
    /// The recovery key of those backups.
    var typedKey = "" { didSet { if typedKey != oldValue { problem = nil } } }

    /// What became of a setup that is finished.
    struct Finished: Equatable {
        /// The new destination, which is in the list now.
        var id: UUID
        /// Why macOS has not started the first backup.
        var jobProblem: Explanation?
    }

    @ObservationIgnored private let backend: any Backend
    @ObservationIgnored private let mac: any Mac
    @ObservationIgnored private let onFinish: (Finished) async -> Void
    @ObservationIgnored private let onChooseExisting: () -> Void
    @ObservationIgnored private let onOpen: (any StoredBackups) -> Void
    @ObservationIgnored private var work: Task<Void, Never>?

    /// - Parameters:
    ///   - current: the settings, or nil if there are none that can be used.
    ///   - isAfterDamage: whether there are some that are damaged.
    ///   - onChooseExisting: called when the user wants to open existing backups, before anything is entered.
    ///   - onOpen: called with existing backups that the user has opened.
    ///   - onFinish: called when setup is finished.
    init(
        backend: any Backend, mac: any Mac, current: BackupSettings? = nil,
        isAfterDamage: Bool = false,
        onChooseExisting: @escaping () -> Void = {},
        onOpen: @escaping (any StoredBackups) -> Void = { _ in },
        onFinish: @escaping (Finished) async -> Void = { _ in }
    ) {
        isFurther = current?.destinations.isEmpty == false
        asksForFiles = current == nil
        title = Self.title(hasSettings: current != nil)
        self.isAfterDamage = isAfterDamage
        self.onChooseExisting = onChooseExisting
        self.onOpen = onOpen
        self.backend = backend
        self.mac = mac
        self.onFinish = onFinish
        if let saved = current?.selection {
            selection = saved
            leftOutBefore = saved.leftOut
        }
    }

    /// As the button in the menu that opens it.
    static func title(hasSettings: Bool) -> String {
        hasSettings ? "Add Backup Location" : AppWindow.setup.title
    }

    /// What is still to do once setup is finished. Nobody else says it, because then all is well with the new one.
    var reminder: String? {
        guard isAfterDamage else { return nil }
        return """
            The old settings could not be used. If you had several backup locations, add each of the others again in \
            Settings, with a new folder. Until then, nothing is backed up there.
            """
    }

    // MARK: Going through the steps

    /// Whether everything for this step is there.
    var canContinue: Bool {
        if isBusy { return false }
        switch step {
        case .destination:
            if opensExisting && trimmed(typedKey).isEmpty { return false }
            switch kind {
            case .disk: return folder != nil
            case .server: return isServerConfirmed && server.isFilled
            case .s3: return s3.isFilled
            }
        case .files: return true
        case .folders: return access != nil && blocked.isEmpty
        // That a disk looks too small is only a warning.
        case .space: return kind == .disk || sizeLimit.bytes != nil
        case .sheet: return sheet != nil
        case .check: return groups.allSatisfy { typed[$0]?.isEmpty == false }
        case .done: return false
        }
    }

    var canGoBack: Bool {
        !isBusy && (step != .destination || opensExisting) && step != .done
    }

    /// Finishes this step and goes to the next one. If something is wrong, it stays and says so.
    func next() async {
        guard canContinue else { return }
        switch step {
        case .destination where opensExisting:
            await perform {
                let backups = try await self.backend.openExisting(
                    self.destination(), key: RecoveryKey(typed: self.typedKey))
                try Task.checkCancellation()
                self.typedKey = ""
                self.onOpen(backups)
            }
        case .destination:
            await perform {
                try await self.backend.prepare(self.destination())
                self.groups = RecoveryKey.randomGroups()
                self.typed = [:]
                // They belong to the place.
                self.sizeLimit = SizeLimitForm()
                self.room = nil
                if self.asksForFiles, !self.hasEarlierChoice {
                    self.selection = await self.backend.unfinishedChoice() ?? self.selection
                    self.hasEarlierChoice = true
                }
                // No other page would show it, and another place may have room for everything.
                if !self.asksForFiles {
                    for path in self.selection.leftOut where self.canInclude(path) {
                        self.selection.include(path)
                    }
                }
            }
            if problem == nil, !Task.isCancelled { await enterNextStep() }
        case .files:
            await keepChoice()
            await enterNextStep()
        case .folders, .space:
            problem = nil
            await enterNextStep()
        case .sheet:
            sheet = nil
            await enterNextStep()
        case .check:
            let typed = typed.filter { groups.contains($0.key) }
            var finished: Finished?
            await perform {
                try await self.readSelection()
                do {
                    let id = try await self.backend.finishSetup(
                        keyGroups: typed, selection: self.selection,
                        sizeLimit: self.kind == .disk ? nil : self.sizeLimit.bytes)
                    finished = Finished(id: id)
                } catch let error as HourlyBackupsOff {
                    // Setup is finished all the same, and cannot be done again.
                    finished = Finished(
                        id: error.destination, jobProblem: self.mac.explain(error))
                }
                self.typed = [:]
                self.shownGroups = [:]
                self.step = .done
            }
            guard let finished else { return }
            problem = finished.jobProblem
            await onFinish(finished)
            await mac.askToNotify()
        case .done: break
        }
    }

    /// Goes to the step before. What was entered stays.
    func back() async {
        guard canGoBack else { return }
        problem = nil
        sheet = nil
        if opensExisting { return chooseExisting(false) }
        guard let index = steps.firstIndex(of: step), index > 0 else { return }
        await enter(steps[index - 1])
    }

    private func enterNextStep() async {
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        await enter(steps[index + 1])
        guard step == .space, kind == .disk else { return }
        await checkDisk()
        // Whoever has stopped it stays, and so does whoever has something to decide.
        if problem == nil, !Task.isCancelled, isDiskLargeEnough { await enterNextStep() }
    }

    private func enter(_ new: Step) async {
        // The sheet has to be there first.
        if new == .sheet { return await showSheet() }
        step = new
        if new == .space, kind != .disk, sizeLimit == SizeLimitForm() { await suggestSizeLimit() }
    }

    /// Runs one of the calls here so that it can be ended.
    func start(_ action: @escaping @MainActor (SetupModel) async -> Void) {
        work = Task { await action(self) }
    }

    /// The last step takes only a moment, and what became of it must not get lost.
    var canStop: Bool { isBusy && step != .check }

    /// Ends what is going on, and stays at this step.
    func stop() {
        if canStop { work?.cancel() }
    }

    /// Ends what is going on and forgets the key. Setup can begin again later.
    func cancel() {
        stop()
        sheet = nil
        shownGroups = [:]
        typed = [:]
        // Changing it would also clear a message from the last step.
        if !typedKey.isEmpty { typedKey = "" }
    }

    private func perform(_ action: () async throws -> Void) async {
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            if !Task.isCancelled { problem = mac.explain(error) }
        }
    }

    /// What to know while the first backup runs. The page cannot know whether it waits.
    var firstBackupText: String {
        let isDisk = kind == .disk
        let hotspot = """
            If this Mac is on a phone’s hotspot, the backup only starts once you are on Wi-Fi, or with “Back Up Now” in \
            the menu.\n\n
            """
        return """
            \(isDisk ? "" : hotspot)It can take many hours, above all if many files are only in iCloud. You can go on \
            using your Mac. Best leave it plugged in until the backup is done\
            \(isDisk ? ", and your backup disk connected" : ""). If it is interrupted, Backfetch tries again by itself.
            """
    }

    /// What is backed up and what is not, for the last page. If a choice got lost on the way, it shows here.
    var choiceText: String {
        var notBackedUp: [String] = []
        if !includesAppData { notBackedUp.append("app data") }
        if !selection.leftOut.isEmpty { notBackedUp.append("what you left out") }
        return "Backed up: files\(includesAppData ? " and app data" : ""). "
            + (notBackedUp.isEmpty
                ? "" : "Not backed up: \(notBackedUp.joined(separator: " and ")). ")
            + "You can change this in Settings. Photos that are only in iCloud are not included yet."
    }

    // MARK: Destination

    /// Switches between opening backups that exist and beginning new ones.
    func chooseExisting(_ opensExisting: Bool) {
        guard !isBusy, step == .destination else { return }
        self.opensExisting = opensExisting
        // The one is the backup folder itself, the other the place for a new one.
        place = nil
        typedKey = ""
        problem = nil
        if opensExisting { onChooseExisting() }
    }

    func pickFolder() {
        guard
            let url = mac.pickFolder(
                message: opensExisting
                    ? "Choose the backup folder on your backup disk. It contains a file named “config”."
                    : isFurther
                        ? "Choose another disk than for your other backup locations, or a folder on it."
                        : "Choose your backup disk, or a folder on it.",
                button: "Choose")
        else { return }
        place = url
        problem = nil
    }

    /// The full path of the folder for the backups, or nil if something is missing.
    var folder: URL? {
        if opensExisting { return place }
        let name = trimmed(folderName)
        return name.isEmpty ? nil : place?.appending(path: name, directoryHint: .isDirectory)
    }

    private struct NotAName: Error, CustomStringConvertible {
        var description: String { "Choose a name for the folder without “/”." }
    }

    /// Asks the server for its key and shows ours.
    func connect() async {
        await perform {
            let keys = try await self.backend.sshKeys(
                host: self.server.address.host, port: try self.server.portNumber())
            self.sshKeys = keys
        }
    }

    func copyOurKey() {
        guard let sshKeys else { return }
        mac.copy(sshKeys.ours, isSecret: false)
    }

    private func destination() throws -> NewDestination {
        switch kind {
        case .disk:
            guard let folder else { throw CancellationError() }
            let name = trimmed(folderName)
            guard opensExisting || !(name.contains("/") || [".", ".."].contains(name)) else {
                throw NotAName()
            }
            return .folder(folder)
        case .server:
            guard let sshKeys else { throw CancellationError() }
            return .sftp(try server.destination(hostKey: sshKeys.server))
        case .s3:
            return .s3(try s3.destination(), s3.keys)
        }
    }

    // MARK: Files and folders

    /// Mail, Messages and the data of other apps.
    var includesAppData: Bool {
        get { selection.includesAppData }
        set {
            guard newValue != includesAppData else { return }
            selection.includesAppData = newValue
            // Without it, the answers about all other folders are still good.
            if newValue { access = nil }
            sizeLimit = SizeLimitForm()
        }
    }

    /// Lets macOS ask about every folder, or looks again. If all can be opened, setup goes on by itself.
    func askForFolders() async {
        isAskingForFolders = true
        await perform { self.access = try await self.backend.askForFolders(self.selection.parts) }
        // Before the next step, which can take a moment too.
        isAskingForFolders = false
        // Only after a check. Whoever goes back to this step stays there until they go on.
        if problem == nil, !Task.isCancelled, canContinue { await enterNextStep() }
    }

    /// The folders that still stand in the way of a complete backup.
    var blocked: [FolderAccess] { selection.blocked(in: access ?? [], home: mac.home) }

    func leaveOut(_ folder: FolderAccess) async {
        await leaveOut(paths: [folder.path])
    }

    func pickItemsToLeaveOut() async {
        await leaveOut(mac.pickItemsToLeaveOut())
    }

    func leaveOut(_ urls: [URL]) async {
        await leaveOut(paths: urls.map { $0.path(percentEncoded: false) })
    }

    /// All or nothing.
    func leaveOut(paths: [String]) async {
        await change { for path in paths { try $0.leaveOut(path, home: self.mac.home) } }
    }

    /// Whether it was left out in this setup, and not in the settings.
    func canInclude(_ path: String) -> Bool { !leftOutBefore.contains(path) }

    func include(_ paths: Set<String>) async {
        await change { for path in paths where self.canInclude(path) { $0.include(path) } }
    }

    private func change(_ action: (inout Selection) throws -> Void) async {
        // On its own page, the choice only counts with "Continue".
        guard !isBusy, edit(action), step != .files else { return }
        await keepChoice()
        guard step == .space else { return }
        if !blocked.isEmpty {
            // One that macOS does not let us open is not left out any more.
            step = .folders
        } else if filesSize == nil {
            await checkDisk()
        }
    }

    /// Saves the choice for a setup that begins again, because macOS may open the app again on the page of the folders.
    /// If that fails, the user has to choose again then, and the last page says what counts.
    private func keepChoice() async {
        guard asksForFiles else { return }
        await perform { try? await self.backend.saveUnfinishedChoice(self.selection) }
    }

    /// Returns whether anything is different now.
    private func edit(_ action: (inout Selection) throws -> Void) -> Bool {
        var new = selection
        problem = nil
        do {
            try action(&new)
        } catch {
            problem = mac.explain(error)
        }
        guard problem == nil, new != selection else { return false }
        selection = new
        sizeLimit = SizeLimitForm()
        return true
    }

    func short(_ path: String) -> String { mac.short(path) }

    func openFullDiskAccess() { mac.openFullDiskAccess() }

    // MARK: Whether everything fits on the disk

    /// The files that would be backed up now, or nil if that is not known.
    var filesSize: FilesSize? { measured?.applying(selection) }

    /// The largest folders, if leaving them out would help. One that was left out since they were measured keeps its
    /// place, so that a second click does not leave out the next one too.
    var largestFolders: [FilesSize.Folder] {
        guard filesSize != nil, let measured else { return [] }
        let folders = measured.folders.prefix(5).filter { $0.bytes > 0 }
        return isDiskTooSmall || folders.contains(where: isLeftOut) ? folders : []
    }

    func isLeftOut(_ folder: FilesSize.Folder) -> Bool { selection.leftOut.contains(folder.path) }

    /// Not even one backup may fit. False if nobody knows.
    var isDiskTooSmall: Bool {
        guard let filesSize, let room else { return false }
        return filesSize.bytes > room
    }

    /// Only if everything could be measured.
    var isDiskLargeEnough: Bool {
        guard let filesSize, let room else { return false }
        return filesSize.unmeasured.isEmpty && filesSize.bytes <= room
    }

    /// What the comparison says, or nil if there is none at this moment.
    var diskResult: String? {
        guard step == .space, kind == .disk, !isMeasuring else { return nil }
        guard let filesSize else {
            return """
                Backfetch does not know whether your files fit on the disk, because their size was not measured.
                """
        }
        guard let room else {
            return """
                Backfetch does not know whether your files fit on the disk, because it could not find out how much \
                space is free there.
                """
        }
        let about = filesSize.unmeasured.isEmpty ? "about" : "at least"
        let files = "Your files take up \(about) \(filesSize.bytes.bytesInEnglish())"
        if isDiskTooSmall {
            return """
                \(files), but the disk only has room for about \(room.bytesInEnglish()). Leave out some folders, or go back \
                and choose a larger disk.
                """
        }
        return "\(files). The disk has room for about \(room.bytesInEnglish())."
            + (isDiskLargeEnough ? " You can continue." : "")
    }

    /// Compares the files with the disk. If that fails or is cancelled, setup can go on all the same.
    ///
    /// - Parameter isNew: whether to measure the files even if their size is known.
    func checkDisk(isNew: Bool = false) async {
        isMeasuring = true
        defer { isMeasuring = false }
        await perform {
            // First, because it takes no time and is worth something alone. What was free before does not count.
            self.room = nil
            self.room = try await self.backend.roomOnDisk()
            try await self.readSelection()
            if isNew { self.measured = nil }
            if self.filesSize == nil {
                self.measured = try await self.backend.filesSize(self.selection)
            }
        }
    }

    // MARK: Size limit

    /// Adds up the size of the files. If that fails or is cancelled, the user can type a limit all the same.
    func suggestSizeLimit() async {
        isMeasuring = true
        defer { isMeasuring = false }
        await perform {
            try await self.readSelection()
            self.sizeLimit.measured(try await self.backend.filesSize(self.selection).bytes)
        }
    }

    /// The settings window can have changed it since this setup began. What was left out here stays left out.
    private func readSelection() async throws {
        guard !asksForFiles, let current = try await backend.settings()?.selection else { return }
        var new = current
        for path in selection.leftOut where canInclude(path) {
            try new.leaveOut(path, home: mac.home)
        }
        (selection, leftOutBefore) = (new, current.leftOut)
    }

    // MARK: Recovery sheet

    private func showSheet() async {
        await perform {
            let sheet = try await self.backend.newRecoverySheet()
            try Task.checkCancellation()
            self.sheet = sheet
            self.shownGroups = [:]
            for (index, group) in sheet.key.groups.enumerated()
            where !self.groups.contains(index + 1) {
                self.shownGroups[index + 1] = group
            }
            self.step = .sheet
        }
    }

    /// Prints the sheet. After that, the key is no longer on the screen.
    func printSheet() async {
        guard let sheet, mac.print(sheet) else { return }
        await next()
    }

    func copyKey() {
        guard let sheet else { return }
        mac.copy(sheet.key.text, isSecret: true)
    }
}

/// What the user enters for a server.
struct ServerForm: Equatable {
    var host = ""
    var port = "22"
    var user = ""
    var path = ""

    /// Which server it is.
    var address: (host: String, port: String) { (trimmed(host), trimmed(port)) }
    var isFilled: Bool { [host, port, user, path].allSatisfy { !trimmed($0).isEmpty } }

    func portNumber() throws -> Int {
        // 0 is refused with the right words.
        let number = Int(address.port) ?? 0
        try Destination.SFTP.check(host: address.host, port: number)
        return number
    }

    func destination(hostKey: SSHHostKey) throws -> Destination.SFTP {
        try Destination.SFTP(
            user: trimmed(user), host: address.host, port: portNumber(), path: trimmed(path),
            hostKey: hostKey)
    }
}

/// What the user enters for S3 storage.
struct S3Form: Equatable {
    var endpoint = ""
    var bucket = ""
    var folder = ""
    var region = ""
    var keyID = ""
    var secret = ""

    var isFilled: Bool {
        [endpoint, bucket, region, keyID, secret].allSatisfy { !trimmed($0).isEmpty }
    }
    var keys: S3Keys { S3Keys(id: trimmed(keyID), secret: trimmed(secret)) }

    func destination() throws -> Destination.S3 {
        try Destination.S3(
            endpoint: trimmed(endpoint), bucket: trimmed(bucket), prefix: trimmed(folder),
            region: trimmed(region))
    }
}

/// Without the spaces and line breaks that come along when copying.
func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
}

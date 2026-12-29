import BackfetchCore

/// The two places for the backups, as the menu bar shows them. The second one is always here, but nothing on the
/// screen mentions it before it is set up.
@MainActor
final class Places {
    let first: AppModel
    let second: AppModel

    /// - Parameters:
    ///   - first: the only one with questions about the app itself, such as whether to quit.
    ///   - second: must be for ``Place/second``.
    init(first: AppModel, second: AppModel) {
        self.first = first
        self.second = second
        first.other = second
        second.other = first
    }

    /// Those that the user has.
    var listed: [AppModel] { second.isListed ? [first, second] : [first] }

    /// Those with something to restore from, also if the menu shows nothing else about them.
    var restorable: [AppModel] { [first, second].filter(\.canOpenRestore) }

    /// Those with backups of this Mac, where an item from Finder can be.
    var searchable: [AppModel] { [first, second].filter(\.hasBackups) }

    /// Has the restore window of the first place show existing backups, whichever setup they were opened in: it is
    /// the one that there always is.
    func showInRestore(_ others: any StoredBackups) { first.showInRestore(others) }

    subscript(_ place: Place) -> AppModel { place == .first ? first : second }

    /// The dog for both. A problem in one place is never covered by what goes on in the other.
    var dog: Situation.Dog {
        let dogs = listed.map(\.dog)
        return [.needsAttention, .checking, .backingUp].first(where: dogs.contains) ?? .asleep
    }

    /// Whether the menu bar shows that nothing is being backed up, by choice.
    var isDimmed: Bool { first.isTurnedOff && !listed.contains(where: \.needsAttention) }

    /// What the menu bar icon says to VoiceOver, and next to the pointer.
    var iconLabel: String {
        let titles = listed.map { [$0.name, $0.title].compactMap { $0 }.joined(separator: ": ") }
        return "Backfetch: \(titles.joined(separator: ". "))"
    }

    /// Reads the state of both once.
    func refresh() async {
        // The first one asks about the recovery sheet only if nothing is wrong in the second.
        await second.refresh()
        await first.refresh()
    }

    func watch() {
        second.watch()
        first.watch()
    }

    func menuChanged(isOpen: Bool) {
        second.menuChanged(isOpen: isOpen)
        first.menuChanged(isOpen: isOpen)
    }

    func repairJobs() async {
        await first.repairJob()
        await second.repairJob()
    }
}

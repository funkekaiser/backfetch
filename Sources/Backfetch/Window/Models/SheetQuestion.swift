import BackfetchCore
import Foundation
import Observation

/// Asks once a year whether the recovery sheet is still there.
@MainActor @Observable
final class SheetQuestion {
    /// - Parameter sheets: how many there are, one for each destination.
    static func title(sheets: Int) -> String {
        sheets > 1
            ? "Do you still have all \(sheets) recovery sheets?"
            : "Do you still have your recovery sheet?"
    }
    static func text(sheets: Int) -> String {
        sheets > 1
            ? """
            If this Mac is lost, you need one of them to get your files back. Each also says where its backups are. \
            Keep them somewhere other than on this Mac.
            """
            : """
            If this Mac is lost, you cannot get your files back without it. Keep it somewhere other than on this \
            Mac.
            """
    }

    /// Whether the user has to answer.
    private(set) var isDue = false

    @ObservationIgnored private let backend: any Backend
    @ObservationIgnored private let mac: any Mac
    @ObservationIgnored private let clock: () -> Date

    init(backend: any Backend, mac: any Mac, clock: @escaping () -> Date) {
        self.backend = backend
        self.mac = mac
        self.clock = clock
    }

    /// Looks whether it is time, and notifies once. Only call it while nothing is wrong with the backups.
    func look(mayNotify: Bool, sheets: Int) async {
        // No date, or one that cannot be read, only means that the year begins now.
        guard let reminder = try? await backend.sheetReminder() else {
            isDue = false
            try? await backend.save(SheetReminder(seen: clock()))
            return
        }
        isDue = reminder.isDue(now: clock())
        guard isDue, mayNotify, reminder.seen != nil, !Task.isCancelled else { return }
        do {
            // First, or a file that cannot be saved would mean a notification every few seconds.
            try await backend.save(SheetReminder(seen: nil))
        } catch { return }
        await mac.notify(
            Notice(
                title: Self.title(sheets: sheets),
                text: "\(Self.text(sheets: sheets)) You can answer in the Backfetch menu.",
                isReminder: true))
    }

    /// The user still has the sheet.
    func confirm() async throws {
        try await backend.save(SheetReminder(seen: clock()))
        isDue = false
    }
}

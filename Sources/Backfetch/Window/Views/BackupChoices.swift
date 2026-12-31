import SwiftUI

/// The lines of a ``LinedGroup`` with what is backed up. In setup and in the settings.
struct BackupChoices: View {
    @Binding var appData: Bool
    /// For the settings, which have much to show.
    var isDense = false

    var body: some View {
        TickLine(
            title: "Files",
            detail:
                "Your home folder with Desktop, Documents and Downloads, and all of iCloud Drive, including files that are only in iCloud.",
            isDense: isDense)
        TickLine(title: "App data", detail: appDataText, isOn: $appData, isDense: isDense)
    }

    private var appDataText: String {
        "Mail, Messages, Safari, iPhone backups and the data of other apps. "
            + (appData
                ? "Needs Full Disk Access. You get the files back, but some apps may not be able to use them again. Do not count on it for saved passwords."
                : "Without this, mail and notes that are only on this Mac are not backed up.")
    }
}

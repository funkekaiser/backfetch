import BackfetchCore
import Foundation

/// What the windows need from macOS itself. Tests and demo mode have their own version, which touches nothing.
@MainActor
protocol Mac: AnyObject {
    /// The full path of the home folder.
    var home: String { get }
    /// "Reduce motion" in System Settings.
    var reducesMotion: Bool { get }

    /// Lets the user pick one folder. Nil if they cancel.
    func pickFolder(message: String, button: String) -> URL?
    /// Lets the user pick files and folders in the home folder. Empty if they cancel.
    func pickItems(message: String, button: String) -> [URL]
    /// Shows a file or folder in Finder.
    func showInFinder(_ url: URL)
    /// Opens the page for Full Disk Access in System Settings.
    func openFullDiskAccess()
    /// Opens the page for notifications in System Settings.
    func openNotificationSettings()

    /// Prints the sheet without saving it anywhere. Returns false if the user cancels.
    func print(_ sheet: RecoverySheet) -> Bool
    /// Copies something, marked as secret if it must not be kept by clipboard managers or sent to other devices.
    func copy(_ text: String, isSecret: Bool)

    /// Whether the app opens at login.
    var opensAtLogin: Bool { get }
    /// Turns that on or off.
    func setOpensAtLogin(_ isOn: Bool) throws

    /// Whether notifications are shown.
    func mayNotify() async -> Bool
    /// Asks the user whether notifications may be shown. macOS asks only once.
    func askToNotify() async
    /// Shows a notification.
    func notify(_ notice: Notice) async
}

/// Turns an error into words for the user.
func words(for error: any Error) -> String {
    let type = type(of: error)
    // Errors of macOS also describe themselves, but in a form for programmers.
    guard type is any CustomStringConvertible.Type, !(type is NSError.Type) else {
        return error.localizedDescription
    }
    return "\(error)"
}

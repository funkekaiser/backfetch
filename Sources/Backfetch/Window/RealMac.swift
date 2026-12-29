import AppKit
import BackfetchCore
import UserNotifications

/// The Mac that the app runs on.
@MainActor
final class RealMac: NSObject, Mac {
    let home: String
    var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Nil if none are shown.
    private let notifications: UNUserNotificationCenter?

    init(home: String, showsNotifications: Bool) {
        self.home = home
        notifications = showsNotifications ? .current() : nil
        super.init()
        notifications?.delegate = self
    }

    // MARK: Files

    func offer(_ service: FinderService) {
        // A development build has the same name for macOS, and would take the calls of the normal app.
        #if !DEBUG
            NSApp.servicesProvider = service
            // Otherwise the entry is only in the menu after the next login.
            NSUpdateDynamicServices()
        #endif
    }

    func pickFolder(message: String, button: String) -> URL? {
        let panel = panel(message: message, button: button)
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    func pickItems(message: String, button: String) -> [URL] {
        let panel = panel(message: message, button: button)
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(filePath: home, directoryHint: .isDirectory)
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func panel(message: String, button: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        // The link itself is meant, and not what it leads to.
        panel.resolvesAliases = false
        panel.message = message
        panel.prompt = button
        return panel
    }

    func showInFinder(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }

    // MARK: System Settings

    func openFullDiskAccess() {
        openSettings("com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
    }

    func openNotificationSettings() { openSettings("com.apple.Notifications-Settings.extension") }

    private func openSettings(_ page: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(page)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: The recovery sheet

    func print(_ sheet: RecoverySheet) -> Bool {
        let info = NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isVerticallyCentered = false
        for margin in [\NSPrintInfo.leftMargin, \.rightMargin, \.topMargin, \.bottomMargin] {
            info[keyPath: margin] = 50
        }
        let page = SheetPage.view(for: sheet, width: info.paperSize.width - 100)
        let operation = NSPrintOperation(view: page, printInfo: info)
        operation.jobTitle = "Backfetch recovery sheet"
        return operation.run()
    }

    func copy(_ text: String, isSecret: Bool) {
        let board = NSPasteboard.general
        // Otherwise it would also go to the other devices of the user.
        board.prepareForNewContents(with: isSecret ? .currentHostOnly : [])
        board.setString(text, forType: .string)
        if isSecret {
            // Clipboard managers do not keep what has this mark (nspasteboard.org).
            board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        }
    }

    // MARK: Notifications

    func mayNotify() async -> Bool {
        // Without any, there is nothing that the user could turn on.
        guard let notifications else { return true }
        return await notifications.notificationSettings().authorizationStatus == .authorized
    }

    func askToNotify() async {
        // Whatever the answer is, `mayNotify` knows it, and the menu says if they are off.
        _ = try? await notifications?.requestAuthorization(options: [
            .alert, .sound,
        ])
    }

    func notify(_ notice: Notice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.text
        if !notice.isReminder { content.sound = .default }
        let request = UNNotificationRequest(
            identifier: notice.identifier, content: content, trigger: nil)
        // This only fails if notifications are off, which the menu shows.
        try? await notifications?.add(request)
    }
}

extension RealMac: UNUserNotificationCenterDelegate {
    /// Also shows them while one of our windows is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}

/// The recovery sheet as it is printed.
@MainActor
enum SheetPage {
    static func view(for sheet: RecoverySheet, width: Double) -> NSView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        // Black on white, also in dark mode.
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        let text = NSMutableAttributedString(
            string: sheet.text, attributes: [.font: font, .foregroundColor: NSColor.black])
        // What a reader looks for first is larger.
        for (part, size) in [("Backfetch recovery sheet", 18.0), (sheet.key.text, 12.0)] {
            text.addAttribute(
                .font, value: NSFont.monospacedSystemFont(ofSize: size, weight: .bold),
                range: (sheet.text as NSString).range(of: part))
        }
        view.textStorage?.setAttributedString(text)
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        view.sizeToFit()
        return view
    }
}

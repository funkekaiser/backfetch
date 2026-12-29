#if DEBUG
    import AppKit
    import BackfetchCore

    /// Development builds can show made-up data.
    @MainActor
    enum Demo {
        /// Runs demo mode with `--demo [scene]`, writes the pictures with `--screenshots <folder>` or the app
        /// icon with `--icon <folder>`. Otherwise it returns.
        static func runIfAsked(arguments: [String]) {
            func value(after name: String) -> String? {
                arguments.firstIndex(of: name).map { arguments.dropFirst($0 + 1).first ?? "" }
            }
            if let name = value(after: "--demo") {
                guard let scene = DemoScene(rawValue: name.isEmpty ? "complete" : name) else {
                    let names = DemoScene.allCases.map(\.rawValue).joined(separator: ", ")
                    fputs("Demo mode has these scenes: \(names)\n", stderr)
                    exit(EXIT_FAILURE)
                }
                do {
                    let first = DemoBackend(scene: scene)
                    let second = DemoBackend(
                        scene: scene.inSecondPlace,
                        configuration: try DemoData.onServer(sizeLimit: 200_000_000_000),
                        first: first)
                    WindowStart.run(
                        backend: first, second: second, mac: DemoMac(),
                        newVersion: NewVersion(madeUp: "1.2.3"))
                } catch {
                    fputs("\(words(for: error))\n", stderr)
                    exit(EXIT_FAILURE)
                }
            }
            if let folder = value(after: "--screenshots") {
                draw(into: folder) { try await Screenshots.all(into: $0) }
            }
            if let folder = value(after: "--icon") {
                draw(into: folder) { try Screenshots.icon(into: $0) }
            }
        }

        private static func draw(
            into folder: String, _ action: @escaping @MainActor (URL) async throws -> Void
        ) -> Never {
            let app = NSApplication.shared
            // Neither in the Dock nor in front of anything.
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    let folder = URL(filePath: folder, directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(
                        at: folder, withIntermediateDirectories: true)
                    try await action(folder)
                    exit(EXIT_SUCCESS)
                } catch {
                    fputs("\(words(for: error))\n", stderr)
                    exit(EXIT_FAILURE)
                }
            }
            app.run()
            exit(EXIT_FAILURE)
        }
    }

    /// A Mac on which nothing happens.
    @MainActor
    final class DemoMac: Mac {
        let home = DemoData.home
        var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        var allowsNotifications = true
        var folder = URL(filePath: "/Volumes/Backup Disk", directoryHint: .isDirectory)

        func offer(_ service: FinderService) {}
        func pickFolder(message: String, button: String) -> URL? { folder }
        func pickItems(message: String, button: String) -> [URL] {
            [URL(filePath: "\(home)/Projects", directoryHint: .isDirectory)]
        }
        func showInFinder(_ urls: [URL]) {}
        func openFullDiskAccess() {}
        func openNotificationSettings() {}
        func print(_ sheet: RecoverySheet) -> Bool { true }
        func copy(_ text: String, isSecret: Bool) {}
        func mayNotify() async -> Bool { allowsNotifications }
        func askToNotify() async {}
        func notify(_ notice: Notice) async {}
    }
#endif

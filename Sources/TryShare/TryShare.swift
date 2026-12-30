import BackfetchEngine
import Foundation

/// For `scripts/try-share.sh` only, and in no release: tries a real server with the code for shared folders, once started
/// like the app and once by launchd. What it prints is the report, without names and passwords.
@main
enum TryShare {
    static func main() {
        let arguments = CommandLine.arguments
        var isGood = false
        do {
            guard arguments.count == 3 else { throw Unexpected("Use scripts/try-share.sh.") }
            try run(arguments[1], work: URL(filePath: arguments[2]))
            isGood = true
        } catch is Told {
        } catch { say("FAILED \(Trial.words(error))") }
        // The script waits for this line, because it did not start us itself.
        say(isGood ? "END good" : "END bad")
        exit(isGood ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    private static func run(_ part: String, work: URL) throws {
        switch part {
        case "app":
            let input = try FileHandle.standardInput.readToEnd() ?? Data()
            let access = try Access(
                lines: String(decoding: input, as: UTF8.self).split(
                    separator: "\n", omittingEmptySubsequences: false
                ).prefix(4).map(String.init))
            // First, so that "clean" can still sign in after a crash.
            try access.save()
            try trial(access, part, work)
        case "job":
            guard let access = try Access.saved() else {
                throw Unexpected("The job did not find the login in the Keychain.")
            }
            try trial(access, part, work)
        case "clean":
            try ShareMount.removeLeftovers(in: Trial.parent())
            guard let access = try Access.saved() else { return }
            // If nothing was made there, we do not sign in again: too many wrong passwords can lock a user out.
            let hasFolder = FileManager.default.fileExists(atPath: Trial.note(in: work).path)
            if hasFolder { removeFolder(access, work) }
            try Access.forget()
        case "disconnect":
            try disconnect()
        default: throw Unexpected("Use scripts/try-share.sh.")
        }
    }

    private static func removeFolder(_ access: Access, _ work: URL) {
        do {
            try Trial.cleanUp(access)
            // For the script: macOS is not still waiting for the server.
            try Data().write(to: work.appending(path: "server-answers"))
        } catch {
            say(
                "NOTE   The folder “\(access.folder.name)” may still be on the server. Delete it in Finder. "
                    + access.hidingNames(in: Trial.words(error)))
        }
    }

    /// Removes what is still connected. macOS can finish a connection after the program that wanted it is gone, so it looks
    /// for some time.
    private static func disconnect() throws {
        let parent = try Trial.parent()
        for _ in 0..<10 {
            try ShareMount.removeLeftovers(in: parent)
            sleep(1)
        }
        guard try ShareMount.connected(in: parent).isEmpty else {
            throw Unexpected("The shared folder is still connected.")
        }
    }

    private static func trial(_ access: Access, _ part: String, _ work: URL) throws {
        let restic = Bundle.main.bundleURL.appending(path: "Contents/Helpers/restic")
        try Trial(
            access: access, part: part, work: work.appending(path: "work-\(part)"),
            note: Trial.note(in: work), restic: restic
        ).run()
    }

    /// At once, because somebody is waiting for it.
    static func say(_ text: String) {
        // In one piece, because two threads speak.
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}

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
            // First, so that "clean" can still find what a crash leaves on the server.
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
            do {
                try Trial.cleanUp(access)
            } catch {
                say(
                    "NOTE   The folder “\(access.folder.name)” may still be on the server. Delete it in Finder. "
                        + access.hidingNames(in: Trial.words(error)))
            }
            try Access.forget()
        default: throw Unexpected("Use scripts/try-share.sh.")
        }
    }

    private static func trial(_ access: Access, _ part: String, _ work: URL) throws {
        let restic = Bundle.main.bundleURL.appending(path: "Contents/Helpers/restic")
        try Trial(
            access: access, part: part, work: work.appending(path: "work-\(part)"), restic: restic
        ).run()
    }

    /// At once, because somebody is waiting for it.
    static func say(_ text: String) {
        print(text)
        fflush(stdout)
    }
}

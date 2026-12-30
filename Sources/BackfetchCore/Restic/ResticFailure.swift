import Foundation

/// Why restic failed, as far as its exit code tells.
public enum ResticFailure: Equatable, Sendable {
    /// There is no repository at this place.
    case noRepository
    /// Another restic is using the repository, or one was killed and left its lock.
    case locked
    /// The password does not open this repository.
    case wrongPassword
    /// restic was interrupted.
    case stopped
    /// Anything else. What code 3 means depends on the command.
    case other(Int32)

    /// Creates the failure for an exit code, or nil for 0, which is success.
    public init?(exitCode: Int32) {
        switch exitCode {
        case 0: return nil
        case 10: self = .noRepository
        case 11: self = .locked
        case 12: self = .wrongPassword
        case 130: self = .stopped
        default: self = .other(exitCode)
        }
    }

    /// The most useful explanation in restic's output, or nil if there is none.
    public static func reason(in lines: [String]) -> String? {
        var reason = Reason()
        for line in lines { reason.record(BackupMessage(line: line)) }
        return reason.text
    }

    /// Finds the most useful explanation while restic runs.
    ///
    /// If an SFTP connection fails, the final error is the same for every cause and only the output
    /// of `ssh` helps. But that output is often just a greeting from the server. If restic was
    /// stopped while it tried again and again, the last attempt says why.
    struct Reason: Sendable {
        private var fromSSH: String?
        private var final: String?
        private var retry: String?
        private var other: String?

        var text: String? {
            if let final, !final.contains("unable to open repository"),
                !final.contains("ssh command exited")
            {
                return final
            }
            if let fromSSH, let final {
                // One that names a known cause is enough. Otherwise nobody knows which of them matters.
                return [final, fromSSH].first { ![nil, .noSession].contains(KnownCause(in: $0)) }
                    ?? fromSSH + "\n" + final
            }
            return fromSSH ?? final ?? retry ?? other
        }

        mutating func record(_ message: BackupMessage) {
            switch message {
            case .exitError(let code, let message):
                if code != 130 { final = mainLine(of: message) }
            case .unrecognized(let line): record(line)
            default: break
            }
        }

        private mutating func record(_ line: String) {
            if let match = line.wholeMatch(of: /subprocess [^:]+: (.+)/) {
                let text = String(match.1)
                // ssh also prints advice that has nothing to do with the failure.
                if !text.hasPrefix("**"), !text.hasPrefix("Warning:") { fromSSH = text }
            } else if let match = line.wholeMatch(of: /.* retrying after [^:]+: (.+)/) {
                retry = String(match.1)
            } else if !line.hasPrefix("{"), !line.hasPrefix("\rsignal interrupt received") {
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("Fatal: ") {
                    final = mainLine(of: text)
                } else if !text.isEmpty, text.prefixMatch(of: /\[[0-9:]+\]\s/) == nil {
                    // Not one of the lines that show progress.
                    other = text
                }
            }
        }

        /// The first line, unless only a later one names a cause that we know, such as a full disk.
        private func mainLine(of message: String) -> String {
            let lines = message.split(separator: "\n", omittingEmptySubsequences: false)
            var text = lines.first { KnownCause(in: String($0)) != nil } ?? lines[0]
            while text.hasPrefix("Fatal: ") { text = text.dropFirst("Fatal: ".count) }
            return String(text)
        }
    }

    /// Whether a line is about the connection to the destination, and not about a file that is backed up:
    /// from `ssh`, such as the greeting of a server, or because restic tries something again.
    static func isAboutDestination(_ line: String) -> Bool {
        line.hasPrefix("subprocess ssh: ") || isRetry(line)
    }

    /// Whether restic says in this line that something went wrong at the destination and that it tries again.
    static func isRetry(_ line: String) -> Bool {
        line.prefixMatch(of: #/(Save|Load|Stat|List|Remove)\(.* retrying after /#) != nil
    }

    /// Whether restic says in this line that something went wrong at the destination, whether it tries again or not.
    public static func isTroubleAtDestination(_ line: String) -> Bool {
        isRetry(line)
            || line.prefixMatch(of: #/(Save|Load|Stat|List|Remove)\(.*\) failed: /#) != nil
    }
}

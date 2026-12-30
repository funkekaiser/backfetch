import Foundation

/// What the user is told about something that went wrong. The only way from an error to words for the user.
///
/// It says what happened, whether the backups are safe, and what to do now. A cause is only named if it is certain.
public struct Explanation: Hashable, Sendable, ExpressibleByStringInterpolation {
    /// For the user. The first paragraph has all that is important, in about three sentences.
    public var words: String
    /// The words of restic or macOS, only for whoever wants to see them.
    public var details: String?

    /// Creates a value.
    public init(_ words: String, details: String? = nil) {
        self.words = words
        self.details = details
    }

    /// Creates a value without details.
    public init(stringLiteral words: String) { self.init(words) }

    /// Explains any error. Ours do that themselves. Those of macOS are for programmers, and often in another language.
    public init(_ error: any Error) {
        let type = type(of: error)
        if let error = error as? any DetailedError {
            self.init(error.description, details: error.details)
        } else if type is any CustomStringConvertible.Type, !(type is NSError.Type) {
            self.init("\(error)")
        } else {
            let isFull = (error as? CocoaError)?.code == .fileWriteOutOfSpace
            self.init(
                isFull ? Self.fullMac : Self.unknownOnThisMac, details: error.localizedDescription)
        }
    }

    /// Everything in one text, for Terminal and for a question to somebody else.
    public var full: String { [words, detailsLine].compactMap { $0 }.joined(separator: "\n") }

    /// The first paragraph, for the menu and for notifications.
    public var brief: String { Self.brief(words) }

    /// What the ``brief`` leaves out, for whoever wants to see it. Nil if there is nothing.
    public var more: String? {
        let rest = words.dropFirst(brief.count).trimmingCharacters(in: .newlines)
        let all = [rest.isEmpty ? nil : rest, details].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: "\n\n")
    }

    /// The same for words that were saved without their details.
    static func brief(_ words: String) -> String {
        words.firstRange(of: "\n\n").map { String(words[..<$0.lowerBound]) } ?? words
    }

    /// The ``details`` with a word in front, or nil if there are none.
    public var detailsLine: String? { details.map { "Details: \($0)" } }

    /// Only for a known cause that cannot have to do with the stored backups. Left out next to a warning of damage.
    public static let noHarm = "This does not harm the backups you have."

    /// For whatever may have to do with the stored backups. Nobody can promise anything then.
    public static let mayBeHarmed =
        "Backfetch cannot tell whether your stored backups are all right."

    /// If something on this Mac did not work, and nobody knows why.
    public static let unknownOnThisMac =
        "Something did not work on this Mac, and Backfetch does not know why. \(noHarm) Try again, and if that does not help, restart the Mac."

    /// If a small file on this Mac could not be written.
    public static let fullMac =
        "There is no space left on this Mac, so Backfetch could not save something. \(noHarm) Free up some space on this Mac and try again."
}

/// An error whose description is for the user, and that also knows what restic or macOS said.
public protocol DetailedError: Error, CustomStringConvertible {
    /// See ``Explanation/details``.
    var details: String? { get }
}

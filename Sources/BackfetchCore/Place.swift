/// The places that can get backups: one, or two that know nothing of each other. Each has its own settings, status,
/// lock, keys and background job, so that nothing that goes wrong in one can reach the other.
///
/// Everything of the first is named as if there were no second, so a second place changes nothing for it.
public enum Place: CaseIterable, Equatable, Sendable {
    /// The one that setup asks for. It also has the settings that both share.
    case first
    /// Another one, if the user has added it.
    case second

    /// Which one it is not.
    public var other: Place { self == .first ? .second : .first }
}

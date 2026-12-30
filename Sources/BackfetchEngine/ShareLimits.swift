import Foundation

/// How long to wait for a server with a shared folder, in seconds. Sleep does not count.
package struct ShareLimits: Sendable {
    /// Until it is connected. macOS itself gives up after 60 to 87.
    package var connecting: TimeInterval = 60
    /// Until the first look into the folder is answered, because macOS may be asking the user. In setup, somebody
    /// needs time to read that question.
    package var firstLook: TimeInterval = 60
    /// Until it is disconnected normally.
    package var disconnecting: TimeInterval = 60
    /// The same after a stop.
    package var disconnectingAfterStop: TimeInterval = 10
    /// Until what crashed programs have left is disconnected by force.
    package var leftovers: TimeInterval = 10
    /// Until restic ends by itself after a stop.
    package var stopping: TimeInterval = 30
    /// Until a killed restic is gone, once the share is disconnected by force.
    package var killing: TimeInterval = 10
    /// How often to ask for a sign of life while restic works.
    package var betweenSigns: TimeInterval = 60
    /// An answer that takes longer counts as an interruption.
    package var slowSign: TimeInterval = 10
    /// Without an answer for that long, the server is gone.
    package var noSign: TimeInterval = 5 * 60

    /// The usual ones.
    package init() {}
}

/// The space where files are restored to.
public struct RestoreSpace: Equatable, Sendable {
    /// Bytes that can still be written.
    public var free: Int64
    /// Whether it is on the disk with the home folder. If that ran full, macOS and our own job would no longer work.
    public var isOnThisMac: Bool

    /// Creates a value.
    public init(free: Int64, isOnThisMac: Bool) {
        self.free = free
        self.isOnThisMac = isOnThisMac
    }

    /// How many bytes too few there are, or nil if there are enough as far as is known.
    ///
    /// On another disk, only the size of the files counts, so that a few small ones also fit on a USB stick.
    ///
    /// - Parameters:
    ///   - total: the size of all that will be restored, as far as restic knows it.
    ///   - now: the same place while the restore runs. Other programs can write there too.
    public func missing(for total: Int64, now: RestoreSpace) -> Int64? {
        let reserve = isOnThisMac ? BackupWatch.floor : 0
        let missing = max(total + reserve - free, reserve - now.free)
        return missing > 0 ? missing : nil
    }
}

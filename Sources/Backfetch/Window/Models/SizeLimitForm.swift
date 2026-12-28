import BackfetchCore

/// How much space the backups may use on a server or in cloud storage, as the user types it.
struct SizeLimitForm: Equatable {
    /// In whole gigabytes, as storage is sold.
    var gigabytes = ""
    /// How many bytes the files take up, or nil if that is not known (yet).
    private(set) var filesSize: Int64?

    private static let gigabyte: Int64 = 1_000_000_000

    init() {}

    /// Begins with the limit that is in force, if there is one.
    init(current: Int64?) {
        if let current { gigabytes = Self.text(current) }
    }

    /// Takes note of the size of the files, and suggests a limit if nothing was typed.
    mutating func measured(_ filesSize: Int64) {
        self.filesSize = filesSize
        if trimmed(gigabytes).isEmpty {
            gigabytes = Self.text(Configuration.suggestedSizeLimit(filesSize: filesSize))
        }
    }

    /// The limit, or nil if this is not a number that can be used.
    var bytes: Int64? {
        // The upper end is far above any storage, and keeps the product below the largest number.
        guard let number = Int64(trimmed(gigabytes)), (1...1_000_000_000).contains(number) else {
            return nil
        }
        return number * Self.gigabyte
    }

    var isWrong: Bool { !trimmed(gigabytes).isEmpty && bytes == nil }

    /// Whether not even one backup of all files may fit.
    var isTooLow: Bool {
        guard let bytes, let filesSize else { return false }
        return bytes < filesSize
    }

    /// Rounded up, and never 0.
    private static func text(_ bytes: Int64) -> String {
        "\(max(1, (bytes + gigabyte - 1) / gigabyte))"
    }
}

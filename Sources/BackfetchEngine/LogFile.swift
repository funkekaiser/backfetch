import BackfetchCore
import Foundation

/// The log: one small text file in our folder, to which the job, the app and the Terminal commands add lines.
///
/// Nothing depends on it. If a line cannot be written, it is left out, and nobody waits for it longer than a moment.
public struct LogFile: Sendable {
    static let name = "log.txt"
    /// How many bytes it may have. If a new line does not fit, the older half goes.
    static let limit = 500_000
    static let header =
        "What Backfetch did. It never sends this file to anybody. There are no names of files, folders or servers in it.\n"

    /// Where it is. It may not be there yet.
    public let url: URL
    /// How often it tries to get the lock, 100 times a second.
    var patience = 100

    init(folder: URL) { url = folder.appending(path: Self.name) }

    /// Adds a line.
    ///
    /// - Parameter location: nil if it is about no single one.
    public func write(_ event: LogEvent, for location: LogLocation? = nil, at time: Date = .now) {
        // Not blocking, in case something else than a file has this name.
        let descriptor = open(
            url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            lock(descriptor)
        else { return }
        // Closing alone is not enough, see ``BackupLock``.
        defer { flock(descriptor, LOCK_UN) }
        // Another process can have added something before we had the lock.
        guard fstat(descriptor, &info) == 0 else { return }
        Self.add(
            Data(event.line(at: time, in: .current, location: location).utf8), to: descriptor,
            size: info.st_size)
    }

    /// Others need it only for one line. If one of them hangs with it, this line is lost.
    private func lock(_ descriptor: Int32) -> Bool {
        for _ in 0..<patience {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return true }
            guard errno == EWOULDBLOCK else { return false }
            usleep(10_000)
        }
        return false
    }

    private static func add(_ line: Data, to descriptor: Int32, size: off_t) {
        if size > 0, size + off_t(line.count) <= limit {
            // Half a line, on a full disk, would spoil the next one.
            if !write(line, to: descriptor, at: size) { ftruncate(descriptor, size) }
            return
        }
        // In the same file and not in a new one, because others may be waiting for the lock of this one.
        let new = Data(header.utf8) + newerHalf(of: descriptor, size: size) + line
        if write(new, to: descriptor, at: 0) { ftruncate(descriptor, off_t(new.count)) }
    }

    /// Whole lines from the end of the file.
    private static func newerHalf(of descriptor: Int32, size: off_t) -> Data {
        var data = Data(count: limit / 2)
        let count = data.withUnsafeMutableBytes {
            pread(descriptor, $0.baseAddress, $0.count, max(0, size - off_t($0.count)))
        }
        guard count > 0 else { return Data() }
        data = data.prefix(count)
        return data.firstIndex(of: UInt8(ascii: "\n")).map { data[($0 + 1)...] } ?? Data()
    }

    private static func write(_ data: Data, to descriptor: Int32, at position: off_t) -> Bool {
        data.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, position) }
            == data.count
    }
}

/// There is no log to show.
struct NoLog: Error, CustomStringConvertible {
    var description: String {
        "There is no log on this Mac. \(Explanation.noHarm) Backfetch begins a new one with the next backup."
    }
}

extension LogProblem {
    /// Keeps only what may be in the log.
    public init(_ error: any Error) {
        switch error {
        case let error as RepositoryError: self.init(error)
        case let error as LaunchProblem: self.init(error)
        case let error as KeychainFailure: self = .keychain(error.status)
        case MissingSecret.recoveryKey: self = .noRecoveryKey
        case MissingSecret.storageLogin: self = .noStorageLogin
        // It has nothing but words, and some of them are known.
        case let error as NotStarted: self.init(reason: error.description, details: error.details)
        case let error as POSIXFailure: self = .system(error.code)
        default: self = .other(ErrorKind(error))
        }
    }

    private init(_ error: LaunchProblem) {
        switch error {
        case .notTurnedOn(let code): self = .jobNotTurnedOn(code)
        case .notTurnedOff(let code), .notStarted(let code), .notStopped(let code):
            self = .launchctl(code)
        case .notSaved: self = .jobNotSaved
        case .noApp: self = .noApp
        case .notMoved: self = .temporaryPlace
        case .moved: self = .appMoved
        }
    }

    private init(_ error: RepositoryError) {
        if let cause = error.knownCause {
            self = .known(cause)
            return
        }
        switch error {
        case .restic(let failure, _): self = .restic(failure)
        case .noAnswer: self = .noAnswer
        case .damaged: self = .damaged
        case .suspectedDamage: self = .suspectedDamage
        case .laterBackup: self = .laterBackup
        case .noCompleteBackup: self = .noCompleteBackup
        case .tooLittleSpace: self = .tooLittleSpace
        case .spaceDidNotAppear: self = .spaceDidNotAppear
        case .alreadyExists, .unexpectedOutput: self = .other(ErrorKind(error))
        }
    }
}

import Foundation

/// Reads the parts of a call. All numbers are big-endian, and everything is filled up to a multiple of 4 bytes.
struct NFSReader: Hashable {
    struct TooShort: Error {}

    private var rest: ArraySlice<UInt8>

    init(_ bytes: [UInt8]) { rest = bytes[...] }

    mutating func number() throws -> UInt32 {
        UInt32(truncatingIfNeeded: try unsigned(bytes: 4))
    }

    mutating func long() throws -> UInt64 { try unsigned(bytes: 8) }

    /// Bytes with their count in front of them.
    mutating func bytes() throws -> [UInt8] {
        let count = Int(try number())
        let result = Array(try take(count))
        _ = try take(-count & 3)
        return result
    }

    private mutating func unsigned(bytes count: Int) throws -> UInt64 {
        try take(count).reduce(0) { $0 << 8 | UInt64($1) }
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard rest.count >= count else { throw TooShort() }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }
}

/// Puts the parts of an answer together.
struct NFSWriter {
    private(set) var bytes: [UInt8] = []

    mutating func add(_ numbers: UInt32...) {
        for number in numbers { withUnsafeBytes(of: number.bigEndian) { bytes += $0 } }
    }

    mutating func add(long numbers: UInt64...) {
        for number in numbers { withUnsafeBytes(of: number.bigEndian) { bytes += $0 } }
    }

    /// Bytes with their count in front of them.
    mutating func add(counted data: some Collection<UInt8>) {
        add(UInt32(data.count))
        bytes += data
        bytes += Array(repeating: 0, count: -data.count & 3)
    }

    mutating func add(_ other: NFSWriter) { bytes += other.bytes }

    /// All of it as it is sent: in one part, with its size and the mark of the last part in front.
    var asMessage: [UInt8] {
        var header = NFSWriter()
        header.add(1 << 31 | UInt32(bytes.count))
        return header.bytes + bytes
    }
}

/// The errors of NFS that we use. macOS passes most of them on under the same number.
enum NFSError: UInt32, Error {
    case notFound = 2
    case unreadable = 5
    case notAllowed = 13
    /// No room on this Mac to fetch the file.
    case noSpace = 28
    case readOnly = 30
    case badHandle = 10001
    /// The list has changed, so it has to be read from the start.
    case oldPosition = 10003
    /// macOS asks again a few seconds later, as often as necessary.
    case tryLater = 10008
}

/// One call from macOS.
struct NFSCall {
    /// The numbers of the calls that we answer. All others would change something.
    enum Procedure: UInt32 {
        case nothing = 0
        case attributes = 1
        case lookUp = 3
        case access = 4
        case readLink = 5
        case read = 6
        case list = 16
        case listWithAttributes = 17
        case volumeSpace = 18
        case volumeInfo = 19
        case limits = 20
    }

    /// Answers can come in any order, so each repeats this number.
    let id: UInt32
    let program: UInt32
    let version: UInt32
    let procedure: UInt32
    /// The user whose program wants something, or nil if the call does not say so.
    let user: UInt32?
    /// What the call is about, still to be read.
    let arguments: NFSReader

    init(_ message: [UInt8]) throws {
        var reader = NFSReader(message)
        id = try reader.number()
        // 0 means that it is a call, and 2 is the version of the protocol around it.
        guard try reader.number() == 0, try reader.number() == 2 else { throw NFSReader.TooShort() }
        program = try reader.number()
        version = try reader.number()
        procedure = try reader.number()
        let kind = try reader.number()
        var sender = NFSReader(try reader.bytes())
        if kind == 1 {
            _ = try sender.number()
            _ = try sender.bytes()
            user = try sender.number()
        } else {
            user = nil
        }
        _ = try reader.number()
        _ = try reader.bytes()
        arguments = reader
    }

    /// What it asks for. The same again if macOS repeats it.
    struct Question: Hashable {
        let procedure: UInt32
        let arguments: NFSReader
    }

    var question: Question { Question(procedure: procedure, arguments: arguments) }

    var isForNFS: Bool { program == 100_003 && version == 3 }

    /// The beginning of every answer.
    var answer: NFSWriter {
        var writer = NFSWriter()
        writer.add(id, 1, 0, 0, 0)
        if isForNFS {
            writer.add(0)
        } else {
            // "Another version", and which one we have.
            writer.add(2, 3, 3)
        }
        return writer
    }

    /// What an answer with an error has after the error: whether attributes follow, always "no".
    var emptyAttributes: Int {
        switch procedure {
        case 1: 0
        case 3...6, 16...20: 1
        case 14: 4
        case 15: 3
        default: 2
        }
    }
}

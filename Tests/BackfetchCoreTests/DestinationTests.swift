import Foundation
import Testing

@testable import BackfetchCore

struct DestinationTests {
    private let volume = UUID()
    private let hostKey: SSHHostKey

    init() throws { hostKey = try #require(SSHHostKey(rawValue: SSHHostKeyTests.ed25519)) }

    private func sftp(
        user: String = "me", host: String = "example.com", port: Int = 22, path: String = "backup"
    ) throws -> Destination.SFTP {
        try .init(user: user, host: host, port: port, path: path, hostKey: hostKey)
    }

    private func s3(
        endpoint: String = "https://s3.example.com", bucket: String = "backup",
        prefix: String? = nil, region: String = "eu-central-1"
    ) throws -> Destination.S3 {
        try .init(endpoint: endpoint, bucket: bucket, prefix: prefix, region: region)
    }

    // MARK: Folder

    @Test func aFolderStaysOnItsVolume() throws {
        #expect(try Destination.Folder(volume: volume, path: "a b/it's/").path == "a b/it's")
        #expect(try Destination.Folder(volume: volume, path: "").path.isEmpty)
        for path in ["/etc", "..", "a/../../b", "a/.", "a\nb", "a\0b"] {
            #expect(throws: InvalidDestination.self, "\(path)") {
                try Destination.Folder(volume: volume, path: path)
            }
        }
    }

    @Test func aFolderCannotBeTakenForAnotherKindOfRepository() {
        #expect(Destination.Folder.repository(at: "/Volumes/A b/c") == "local:/Volumes/A b/c")
    }

    // MARK: SFTP

    @Test(arguments: [
        ("backup", "sftp://me@example.com:22/backup"),
        ("/srv/backup/", "sftp://me@example.com:22//srv/backup"),
        ("/", "sftp://me@example.com:22//"),
        ("it's a/ü%?#", "sftp://me@example.com:22/it%27s%20a/%C3%BC%25%3F%23"),
        // Swift joins a slash and a combining accent into one character.
        ("/\u{301}a", "sftp://me@example.com:22//%CC%81a"),
    ])
    func writesTheSFTPRepository(path: String, repository: String) throws {
        #expect(try sftp(path: path).repository == repository)
    }

    @Test func putsBracketsAroundAnIPv6Address() throws {
        #expect(
            try sftp(host: "fd00::1", port: 2222).repository == "sftp://me@[fd00::1]:2222/backup")
    }

    /// ssh would take a name that starts with a hyphen for an option, which can start programs.
    @Test(arguments: [
        "", "-oProxyCommand=x", "-x", "a b", "a@b", "a/b", "a\nb", "a%b", "ä", "example.com:22",
        "a::zz", "$(x)",
    ])
    func refusesABadHost(host: String) {
        #expect(throws: InvalidDestination.self) { try sftp(host: host) }
    }

    @Test(arguments: ["", "-l", "a b", "a@b", "a:b", "a/b", "a\nb", "ä"])
    func refusesABadUser(user: String) {
        #expect(throws: InvalidDestination.self) { try sftp(user: user) }
    }

    @Test(arguments: [0, -1, 65536])
    func refusesABadPort(port: Int) {
        #expect(throws: InvalidDestination.self) { try sftp(port: port) }
        #expect(throws: InvalidDestination.self) {
            try s3(endpoint: "https://s3.example.com:\(port)")
        }
    }

    @Test(arguments: ["", "~", "~/backup", "a/../b", ".", "a\nb"])
    func refusesABadServerFolder(path: String) {
        #expect(throws: InvalidDestination.self) { try sftp(path: path) }
    }

    @Test func pinsExactlyOneKeyUnderOurOwnName() throws {
        #expect(try sftp().knownHosts == "backfetch \(SSHHostKeyTests.ed25519)\n")
    }

    /// Each of these keeps ssh from using, trusting or asking for something that is not ours, or
    /// from waiting forever.
    @Test(arguments: [
        "IdentityFile=id_backfetch", "IdentitiesOnly=yes", "IdentityAgent=none", "BatchMode=yes",
        "PreferredAuthentications=publickey", "UserKnownHostsFile=known_hosts",
        "GlobalKnownHostsFile=/dev/null", "HostKeyAlias=backfetch", "StrictHostKeyChecking=yes",
        "UpdateHostKeys=no", "ConnectTimeout=15", "ServerAliveInterval=30",
    ])
    func theSSHConfigKeepsToOurOwnFiles(line: String) {
        #expect(Destination.SFTP.sshArguments.contains(line))
    }

    // MARK: S3

    @Test func writesTheS3Repository() throws {
        #expect(try s3().repository == "s3:https://s3.example.com/backup")
        #expect(
            try s3(endpoint: "HTTPS://s3.example.com:9000/", prefix: "/my mac/").repository
                == "s3:https://s3.example.com:9000/backup/my%20mac")
        #expect(try s3(prefix: "").prefix == nil)
    }

    @Test(arguments: ["http://localhost:9000", "http://127.0.0.1"])
    func allowsHTTPOnlyOnThisMac(endpoint: String) throws {
        #expect(try s3(endpoint: endpoint).endpoint == endpoint)
    }

    @Test(arguments: [
        "", "s3.example.com", "http://s3.example.com", "http://localhost.example.com",
        "http://127.0.0.1.example.com", "http://127.0.0.1@example.com", "ftp://example.com",
        "https://", "https://me:secret@example.com", "https://example.com/bucket",
        "https://example.com?a=b", "https://example.com#a", "https://exa mple.com",
        "https://-example.com", "https://example.com\n", "https://example.com:99999999999999999999",
    ])
    func refusesABadEndpoint(endpoint: String) {
        #expect(throws: InvalidDestination.self) { try s3(endpoint: endpoint) }
    }

    @Test(arguments: ["", "a/b", "..", "a b", "a\nb", "-a"])
    func refusesABadBucket(bucket: String) {
        #expect(throws: InvalidDestination.self) { try s3(bucket: bucket) }
    }

    @Test(arguments: ["", " ", "eu central", "eu\n"])
    func refusesABadRegion(region: String) {
        #expect(throws: InvalidDestination.self) { try s3(region: region) }
    }

    @Test func refusesABadPrefix() {
        #expect(throws: InvalidDestination.self) { try s3(prefix: "a/../b") }
        #expect(throws: InvalidDestination.self) { try s3(prefix: "a\u{7f}") }
    }

    // MARK: All kinds

    @Test func givesResticItsOptions() throws {
        let folder = try Destination.Folder(volume: volume, path: "a")
        #expect(Destination.folder(folder).resticArguments.isEmpty)
        #expect(
            try Destination.sftp(sftp()).resticArguments == [
                "-o", "sftp.args=" + Destination.SFTP.sshArguments.joined(separator: " "),
            ])
        #expect(try Destination.s3(s3()).resticArguments == ["-o", "s3.region=eu-central-1"])
    }

    @Test func survivesSavingAndReading() throws {
        let all: [Destination] = [
            .folder(try .init(volume: volume, path: "a b")),
            .sftp(try sftp(path: "/it's")),
            .s3(try s3(prefix: "c")),
        ]
        let data = try JSONEncoder().encode(all)
        #expect(try JSONDecoder().decode([Destination].self, from: data) == all)
    }

    /// A damaged or edited file must not get around the checks.
    @Test(arguments: [
        ("\"example.com\"", "\"-oProxyCommand=x\""), ("\"me\"", "\"-l\""), (":22", ":0"),
        ("\"backup\"", "\"..\""), ("ssh-ed25519", "ssh-other"),
    ])
    func checksAgainWhenReading(original: String, edited: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let saved = String(decoding: try encoder.encode(sftp()), as: UTF8.self)
        try #require(saved.contains(original))
        let changed = saved.replacing(original, with: edited)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(Destination.SFTP.self, from: Data(changed.utf8))
        }
    }

    @Test func checksFoldersAndBucketsAgainWhenReading() {
        let folder = #"{"volume":"\#(volume.uuidString)","path":"../x"}"#
        #expect(throws: InvalidDestination.self) {
            try JSONDecoder().decode(Destination.Folder.self, from: Data(folder.utf8))
        }
        let bucket = #"{"endpoint":"http://example.com","bucket":"b","region":"r"}"#
        #expect(throws: InvalidDestination.self) {
            try JSONDecoder().decode(Destination.S3.self, from: Data(bucket.utf8))
        }
    }
}

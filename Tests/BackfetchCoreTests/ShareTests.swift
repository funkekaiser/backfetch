import Foundation
import Testing

@testable import BackfetchCore

struct ShareValueTests {
    private func share(
        host: String = "nas.local", port: Int? = nil, share: String = "backups",
        folder: String = "Backfetch", user: String = "me"
    ) throws -> Destination.Share {
        try .init(host: host, port: port, share: share, folder: folder, user: user)
    }

    /// macOS would take the characters of a name for parts of the address.
    @Test func everyNameSurvivesInTheAddress() throws {
        #expect(try share().address == "smb://nas.local/backups")
        #expect(try share(host: "fe80::1", port: 4450).address == "smb://[fe80::1]:4450/backups")
        let name = "Büro & Fotos 100% #1?@:"
        let address = try share(share: name).address
        #expect(!address.contains { !$0.isASCII })
        #expect(URL(string: address)?.path(percentEncoded: false) == "/" + name)
    }

    @Test func cleansTheFolder() throws {
        #expect(try share(folder: "/Backups//My Mac/").folder == "Backups/My Mac")
    }

    @Test(arguments: ["CORP\\me", "me@example.com", "Ana María"])
    func allowsUserNamesOfServers(user: String) throws {
        #expect(try share(user: user).user == user)
    }

    @Test(arguments: ["", "a\nb"])
    func refusesABadUser(user: String) {
        #expect(throws: InvalidDestination.self) { try share(user: user) }
    }

    @Test(arguments: ["", "a/b", ".", "..", "a\nb"])
    func refusesABadShare(name: String) {
        #expect(throws: InvalidDestination.self) { try share(share: name) }
    }

    /// Windows and some servers cannot show the others.
    @Test(arguments: [
        "", "/", "..", "a/../b", "a\nb", "a:b", "a*", "a?", "\"a", "<a", "a>", "a|b", "a\\b", "a.",
        "a ", "a./b", "a /b",
    ])
    func refusesABadFolder(folder: String) {
        #expect(throws: InvalidDestination.self) { try share(folder: folder) }
    }

    @Test func refusesABadServer() {
        for host in ["", "a b", "nas:445", "a/b", "me@nas"] {
            #expect(throws: InvalidDestination.self) { try share(host: host) }
        }
        #expect(throws: InvalidDestination.self) { try share(port: 0) }
    }

    @Test func checksAgainWhenReading() throws {
        let saved = String(decoding: try JSONEncoder().encode(share()), as: UTF8.self)
        #expect(
            try JSONDecoder().decode(Destination.Share.self, from: Data(saved.utf8)) == share())
        let changed = saved.replacing("\"Backfetch\"", with: "\"..\"")
        #expect(throws: InvalidDestination.self) {
            try JSONDecoder().decode(Destination.Share.self, from: Data(changed.utf8))
        }
    }

    /// As macOS lists a connected share.
    @Test func recognisesItselfInTheListOfVolumes() throws {
        let nas = try share(share: "Büro 1", user: "CORP\\me")
        for device in [
            "//me@nas.local/B%C3%BCro%201", "//NAS.local/Bu%CC%88ro%201",
            "//CORP;me@nas.local:445/B%C3%BCro%201", "//me%40x@nas.local/b%C3%BCro%201",
        ] {
            #expect(nas.isConnected(as: device), "\(device)")
        }
        for device in [
            "//me@nas.local/B%C3%BCro", "//me@other.local/B%C3%BCro%201", "/dev/disk3s5", "",
            "//me@nas.local:4450/B%C3%BCro%201", "//me@nas.local/B%C3%BCro%201/more",
        ] {
            #expect(!nas.isConnected(as: device), "\(device)")
        }
        #expect(try share(host: "fe80::1", port: 1).isConnected(as: "//me@[fe80::1]:1/backups"))
    }
}

struct ShareProblemTests {
    @Test(arguments: [
        (80, ShareProblem.loginRefused, false), (60, .noSuchShare("backups"), false),
        (61, .notOffered, true), (65, .notFound, true), (2, .other(2), false),
        (-6600, .other(-6600), false),
    ])
    func knowsTheCodesOfMacOS(code: Int32, problem: ShareProblem, canWait: Bool) {
        #expect(ShareProblem(code: code, share: "backups") == problem)
        #expect(problem.canWait == canWait)
    }

    /// Only a server that cannot be reached may be waited for without a word. Everything else needs somebody.
    @Test func onlyAServerThatIsAwayIsWaitedFor() {
        #expect(ShareProblem.all.filter(\.canWait) == [.silent, .notOffered, .notFound])
    }

    @Test func eachSaysWhetherTheBackupsAreSafeExceptInSetup() {
        for problem in ShareProblem.all {
            #expect(problem.description.hasSuffix("Your older backups were not changed."))
            #expect(!problem.textInSetup.contains("older backups"))
            #expect(problem.description.hasPrefix(problem.textInSetup))
        }
    }

    @Test(arguments: [
        ("ls: x: Operation not permitted", ShareProblem.blockedByMacOS),
        ("ls: x: Permission denied", .noPermission),
        ("mkdir: x: Read-only file system", .noPermission),
        ("ls: x: No such file or directory", .folderMissing),
        ("ls: x: Input/output error", .interrupted), ("", .interrupted),
    ])
    func knowsTheWordsOfTheTools(errors: String, problem: ShareProblem) {
        #expect(ShareProblem(toolErrors: errors) == problem)
    }
}

extension ShareProblem {
    fileprivate static let all: [Self] = [
        .loginRefused, .noSuchShare("backups"), .silent, .notOffered, .notFound, .other(1),
        .otherShare, .blockedByMacOS, .noFirstAnswer, .noPermission, .folderMissing,
        .stoppedAnswering, .interrupted,
    ]
}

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
    @Test(
        arguments: [
            (80, 1, ShareProblem.loginRefused), (60, 1, .noSuchShare("backups")),
            // The same code, but here nobody knows whether there is such a folder.
            (60, 60, .silent), (61, 1, .notOffered), (65, 1, .notFound),
        ] as [(Int32, Double, ShareProblem)])
    func knowsTheCodesOfMacOS(code: Int32, seconds: Double, problem: ShareProblem) {
        #expect(ShareProblem(code: code, share: "backups", after: seconds) == problem)
    }

    @Test func namesACodeThatItDoesNotKnowOnlyInTheDetails() throws {
        let problem = ShareProblem(code: -6600, share: "backups", after: 1)
        #expect(!problem.description.contains("6600"))
        #expect(try #require(Explanation(problem).details).contains("6600"))
    }

    /// Without a word about older backups in setup, because there are none.
    @Test(arguments: ShareProblem.all)
    func eachSaysWhetherTheBackupsAreSafeExceptInSetup(problem: ShareProblem) {
        let isUnclear =
            switch problem {
            // The backups were in that folder, and nobody knows what an unknown problem is.
            case .folderMissing, .unknown: true
            default: false
            }
        #expect(problem.description.contains(Explanation.noHarm) != isUnclear)
        #expect(problem.description.contains(Explanation.mayBeHarmed) == isUnclear)
        for words in [Explanation.noHarm, Explanation.mayBeHarmed] {
            #expect(!problem.textInSetup.contains(words))
        }
    }

    @Test(arguments: [
        ("ls: x: Operation not permitted", ShareProblem.blockedByMacOS),
        ("ls: x: Permission denied", .noPermission),
        ("mkdir: x: Read-only file system", .noPermission),
        ("cp: x: No space left on device", .full), ("mkdir: x: Disc quota exceeded", .full),
        ("ls: x: No such file or directory", .folderMissing),
        ("ls: x: Input/output error", .interrupted),
        ("ls: x: Something else", .unknown("ls: x: Something else")),
        ("", .unknown("There was no message.")),
    ])
    func knowsTheWordsOfTheTools(errors: String, problem: ShareProblem) {
        #expect(ShareProblem(toolErrors: errors) == problem)
    }
}

extension ShareProblem {
    fileprivate static let all: [Self] = [
        .loginRefused, .noSuchShare("backups"), .silent, .notOffered, .notFound, .otherShare,
        .blockedByMacOS, .noFirstAnswer, .noPermission, .full, .folderMissing, .stoppedAnswering,
        .interrupted, .unknown("code 1"),
    ]
}

import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

/// Our rule and restic's must agree. If only we excluded a file, it would be downloaded without us
/// knowing; if only restic did, it would be missing without us saying so.
struct ExclusionAgreementTests {
    private let scratch: Scratch

    init() throws { scratch = try Scratch() }

    /// Each name with neighbours that a badly escaped pattern would match as well.
    private static let names: [(excluded: String, kept: [String])] = [
        ("with space", ["with", "with  space"]),
        (" edges ", ["edges"]),
        ("a[bc]d", ["abd", "acd"]),
        ("a[", ["a"]),
        ("s*r", ["star", "sr"]),
        ("*", ["anything"]),
        ("**", ["anything else"]),
        ("q?k", ["quk"]),
        ("back\\slash", ["backslash"]),
        ("end\\", ["end"]),
        ("esc\\*", ["esc*", "esc\\x"]),
        ("$HOME", ["HOME"]),
        ("!not", ["not"]),
        ("-dash", ["dash"]),
        ("#hash", ["hash"]),
        ("a,b", ["a", "b"]),
        ("{x,y}", ["x", "y"]),
        ("line\nbreak", ["line"]),
        ("composed \u{fc}", ["composed u"]),
        ("decomposed u\u{308}", ["decomposed u"]),
    ]

    @Test func resticTheScanAndTheRuleAgree() throws {
        var rules = ["tree/star/*/x", "tree/case/NAME", "tree/form/u\u{308}", "outside"]
            .map(scratch.path(of:))
        var files = [
            "tree/star/x/kept", "tree/star/a/x/skipped", "tree/star/.b/x/skipped",
            "tree/star/a/b/x/kept",
            "tree/case/name/kept",
            "tree/form/\u{fc}/kept",
            // Sources inside an excluded folder. restic always takes a source itself.
            "outside/source/skipped", "outside/kept",
        ]
        for name in Self.names {
            // Names apply everywhere, so they need an ending of their own.
            rules.append(name.excluded + "~")
            var folders = [("name/deep", "~")]
            // In a path, a component that is just "*" is the wildcard.
            if name.excluded != "*" {
                rules.append(scratch.path(of: "tree/path/\(name.excluded)"))
                rules.append(scratch.path(of: "tree/any/*/\(name.excluded)"))
                folders += [("path", ""), ("any/one", "")]
            }
            for (folder, end) in folders {
                files.append("tree/\(folder)/\(name.excluded)\(end)/skipped")
                files += name.kept.map { "tree/\(folder)/\($0)\(end)/kept" }
            }
        }
        for file in Set(files) { try scratch.createICloudOnlyFile(file) }
        let exclusions = try rules.map { try #require(Exclusion(rawValue: $0)) }
        let sources = ["tree", "outside/source", "outside/kept"]

        let restic = scratch.restic()
        #expect(try restic.run(["init"], onLine: { _ in }).code == 0)
        let output = Lines()
        let arguments =
            ["backup", "--json"] + exclusions.flatMap(\.resticArguments)
            + sources.map(scratch.path(of:))
        let backup = try scratch.restic().run(arguments, onLine: output.add)
        #expect(backup.code == 0, "\(output.all)")
        let listing = Lines()
        #expect(try restic.run(["ls", "latest", "--json"], onLine: listing.add).code == 0)

        // Bytes, because Swift takes both Unicode forms of an umlaut for equal.
        let all = Set(files.map { Array(scratch.path(of: $0).utf8) })
        let expected = all.filter { $0.ends(with: "/kept") }
        let inSnapshot = try Set(listing.all.compactMap(Self.filePath))
        let scanned = Set(
            try scratch.scan(sources, exclusions: exclusions).files.map { Array($0.path.utf8) })
        let inSources = all.filter { !$0.ends(with: "/outside/kept") }
        let notMatched = inSources.filter { path in !exclusions.contains { $0.matches(utf8: path) }
        }
        #expect(Self.names.count < expected.count)
        #expect(Self.differences(inSnapshot, expected).isEmpty)
        #expect(Self.differences(scanned, expected).isEmpty)
        #expect(Self.differences(notMatched, expected.intersection(inSources)).isEmpty)
    }

    private static func filePath(_ line: String) throws -> [UInt8]? {
        struct Node: Decodable {
            var type: String?
            var path: String?
        }
        let node = try JSONDecoder().decode(Node.self, from: Data(line.utf8))
        return node.type == "file" ? node.path.map { Array($0.utf8) } : nil
    }

    private static func differences(_ one: Set<[UInt8]>, _ other: Set<[UInt8]>) -> [String] {
        one.symmetricDifference(other).map { String(decoding: $0, as: UTF8.self) }.sorted()
    }
}

extension [UInt8] {
    fileprivate func ends(with text: String) -> Bool {
        suffix(text.utf8.count).elementsEqual(text.utf8)
    }
}

import Foundation
import Testing

@testable import Backfetch

/// What the app says about the work of others. Whether all of it is there is tested in `scripts/licences-test.py`.
struct CreditsTests {
    @Test func resticComesFirst() throws {
        let credits = try Credits.load()
        #expect(credits.others.first?.name == "restic")
        #expect(credits.others.first?.link.host() == "restic.net")
        #expect(credits.others.map(\.kind).contains(.font))
    }

    @Test func everyTextCanBeShown() throws {
        let credits = try Credits.load()
        for credit in credits.others {
            #expect(try credits.text(of: credit.file).contains("Copyright"), "\(credit.name)")
        }
        #expect(try credits.text(of: Credits.ownLicence).contains("GNU GENERAL PUBLIC LICENSE"))
    }

    @Test func theNoticeSaysWhatTheLicenceAsksFor() {
        let notice = Credits.notice
        #expect(notice.contains("Copyright ©"))
        #expect(notice.contains("GNU General Public License, version 3 or later"))
        #expect(notice.contains("without any warranty"))
    }

    @Test func missingOrBrokenCreditsAreAnError() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-credits-\(UUID().uuidString)")
        #expect(throws: (any Error).self) { try Credits.load(from: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("[]".utf8).write(to: folder.appending(path: "credits.json"))
        #expect(throws: (any Error).self) { try Credits.load(from: folder) }
        try Data("no list".utf8).write(to: folder.appending(path: "credits.json"))
        #expect(throws: (any Error).self) { try Credits.load(from: folder) }
    }
}

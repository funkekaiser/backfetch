import AppKit
import BackfetchCore
import PDFKit
import Testing

@testable import Backfetch

/// Prints into a PDF, the same way as on paper.
@MainActor
struct PrintedSheetTests {
    private let key = RecoveryKey.random()

    private func print(_ sheet: RecoverySheet, on paper: NSSize) throws -> PDFDocument {
        let page = SheetPage(sheet: sheet, paper: paper)
        let document = try #require(PDFDocument(data: page.dataWithPDF(inside: page.bounds)))
        if let folder = ProcessInfo.processInfo.environment["BACKFETCH_KEEP_SHEETS"] {
            let name = "\(sheet.place.count)-\(sheet.place[0].value.count)-\(Int(paper.width))"
            document.write(toFile: "\(folder)/\(name).pdf")
        }
        return document
    }

    private func isOnIt(_ text: String, _ document: PDFDocument) -> Bool {
        // Lines may break anywhere.
        func joined(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        return joined(document.string ?? "").contains(joined(text))
    }

    /// A4 and US Letter. A key with only wide letters must fit too, and long names of folders.
    @Test(arguments: [NSSize(width: 595, height: 842), NSSize(width: 612, height: 792)])
    func everythingIsOnOnePageAndCanBeCopied(paper: NSSize) throws {
        let folder = "/Volumes/" + String(repeating: "Long name ", count: 40) + "/Backfetch"
        let sheets = [
            RecoverySheet(folder: "/Volumes/Backup Disk/Backfetch", key: key),
            RecoverySheet(folder: folder, key: key),
            RecoverySheet(
                storage: try .init(
                    endpoint: "https://s3.example.com", bucket: "anna", prefix: "my mac",
                    region: "eu-central-1"),
                key: try RecoveryKey(typed: String(repeating: "w", count: key.text.count - 7))),
        ]
        for sheet in sheets {
            let document = try print(sheet, on: paper)
            #expect(document.pageCount == 1)
            #expect(isOnIt(sheet.key.text, document))
            for field in sheet.place { #expect(isOnIt(field.value, document), "\(field.name)") }
            for step in sheet.steps {
                #expect(isOnIt(step.text, document))
                for command in step.commands { #expect(isOnIt(command, document), "\(command)") }
            }
            #expect(isOnIt(sheet.alsoNeeded, document))
            #expect(isOnIt("Try an older backup.", document))
        }
    }
}

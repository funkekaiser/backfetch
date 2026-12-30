import AppKit
import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

/// "Show Earlier Versions in Backfetch" in Finder. Nothing here is registered with macOS.
@MainActor
struct FinderServiceTests {
    /// What the app is asked to show, and what Finder is told.
    private func call(_ fill: (NSPasteboard) -> Void) -> (shown: [String], error: String?) {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        fill(pasteboard)
        var shown: [String] = []
        var error: NSString?
        FinderService { shown.append($0) }
            .showEarlierVersions(pasteboard, userData: nil, error: &error)
        return (shown, error as String?)
    }

    @Test(
        arguments: [
            "/Users/anna/a.txt", "/Users/anna/[a] *?#%20.txt", "/Users/anna/u\u{308}.txt",
            "/Users/anna/\u{fc}.txt", "/Users/anna/two\nlines", "/",
        ])
    func getsTheExactPath(path: String) throws {
        // `URL(filePath:)` would change the Unicode form.
        let encoded = try #require(
            path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed))
        let result = call { $0.setString("file://\(encoded)", forType: .fileURL) }
        #expect(result.shown.map { Array($0.utf8) } == [Array(path.utf8)] && result.error == nil)
    }

    @Test func aFolderHasNoSlashAtTheEnd() {
        let folder = URL(filePath: "/Users/anna/Letters", directoryHint: .isDirectory) as NSURL
        #expect(call { $0.writeObjects([folder]) }.shown == ["/Users/anna/Letters"])
    }

    @Test func onlyTheFirstOfSeveralCounts() {
        let urls = ["/Users/anna/a", "/Users/anna/b"].map { URL(filePath: $0) as NSURL }
        #expect(call { $0.writeObjects(urls) }.shown == ["/Users/anna/a"])
    }

    /// Any program can call the service.
    @Test func anythingElseIsRefused() {
        let web = NSURL(string: "https://example.com/a")
        let nonsense: [(NSPasteboard) -> Void] = [
            { _ in }, { $0.setString("/Users/anna/a", forType: .string) },
            { if let web { $0.writeObjects([web]) } },
            { $0.setString("https://example.com/a", forType: .fileURL) },
            { $0.setString("file:///.file/id=1.2", forType: .fileURL) },
            { $0.setString("file:///Users/%FF", forType: .fileURL) },
            { $0.setString("file:relative", forType: .fileURL) },
            { $0.setString("", forType: .fileURL) },
            { $0.setData(Data([0xff, 0, 0xfe]), forType: .fileURL) },
        ]
        for (index, fill) in nonsense.enumerated() {
            let result = call(fill)
            #expect(result.shown.isEmpty && result.error != nil, "\(index): \(result.shown)")
        }
    }

    /// Otherwise the item would be in the menu and do nothing.
    @Test func infoPlistNamesTheMethod() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../packaging/Info.plist")
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: file), format: nil)
        let services = try #require((info as? [String: Any])?["NSServices"] as? [[String: Any]])
        let service = try #require(services.first)
        let name = try #require(service["NSMessage"] as? String)
        #expect(services.count == 1)
        #expect(
            FinderService { _ in }
                .responds(to: NSSelectorFromString("\(name):userData:error:")))
        #expect(service["NSPortName"] as? String == "Backfetch")
        #expect((service["NSRequiredContext"] as? [String: Any])?.isEmpty == true)
    }
}

/// From the path in Finder to the one in the backup.
struct FinderItemTests {
    private let folder: URL
    private var home: String { folder.path + "/anna" }
    private var iCloud: String { home + "/Library/Mobile Documents/com~apple~CloudDocs" }

    init() throws {
        // Itself behind a link, as every folder for temporary files.
        folder = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-test-\(UUID().uuidString)")
        for name in ["Documents/Letters", "Library/Mobile Documents/com~apple~CloudDocs/Trip"] {
            try FileManager.default.createDirectory(
                atPath: "\(home)/\(name)", withIntermediateDirectories: true)
        }
        for path in ["\(home)/Documents/a.txt", "\(iCloud)/b.txt", "\(folder.path)/c.txt"] {
            try Data("x".utf8).write(to: URL(filePath: path))
        }
    }

    private func link(_ path: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: path, withDestinationPath: target)
    }

    private func remove() { try? FileManager.default.removeItem(at: folder) }

    @Test func ordinaryPathsStayAsTheyAre() {
        defer { remove() }
        for (path, isFolder) in [
            (home, true), ("\(home)/Documents", true), ("\(home)/Documents/a.txt", false),
            (iCloud, true), ("\(iCloud)/Trip", true), ("\(iCloud)/b.txt", false),
        ] {
            #expect(FinderItem(at: path, home: home) == .init(path: path, isFolder: isFolder))
        }
    }

    /// With "Desktop & Documents Folders" in iCloud Drive, one of the two is a link to the other.
    @Test func aLinkInICloudDriveLeadsToTheRealFolder() throws {
        defer { remove() }
        try link("\(iCloud)/Documents", to: "\(home)/Documents")
        for name in ["Documents", "Documents/Letters", "Documents/a.txt"] {
            #expect(FinderItem(at: "\(iCloud)/\(name)", home: home).path == "\(home)/\(name)")
        }
    }

    @Test func aLinkInTheHomeFolderLeadsToICloudDrive() throws {
        defer { remove() }
        try link("\(home)/Desktop", to: "Library/Mobile Documents/com~apple~CloudDocs/Trip")
        try link("\(home)/iCloud", to: iCloud)
        #expect(
            FinderItem(at: "\(home)/Desktop", home: home)
                == .init(path: "\(iCloud)/Trip", isFolder: true))
        #expect(
            FinderItem(at: "\(home)/iCloud/b.txt", home: home)
                == .init(path: "\(iCloud)/b.txt", isFolder: false))
    }

    @Test func theRealPathOfTheHomeFolderIsTheSameFolder() throws {
        defer { remove() }
        let other = folder.path + "/other"
        try link(other, to: "anna")
        #expect(FinderItem(at: "\(other)/Documents/a.txt", home: home).path.hasPrefix(home + "/"))
        #expect(FinderItem(at: "\(home)/Documents", home: other).path == "\(other)/Documents")
    }

    /// Something can be deleted between the click and now, and a link can lead nowhere.
    @Test func whatIsGoneIsSearchedAsAFile() throws {
        defer { remove() }
        try link("\(iCloud)/Documents", to: "\(home)/Documents")
        try link("\(home)/broken", to: "nowhere")
        for (path, expected) in [
            ("\(iCloud)/Documents/gone", "\(home)/Documents/gone"),
            ("\(home)/broken", "\(home)/broken"), ("\(home)/no/such/a", "\(home)/no/such/a"),
        ] {
            #expect(
                FinderItem(at: path, home: home) == .init(path: expected, isFolder: false))
        }
    }

    /// restic compares bytes, and the disk does not.
    @Test func getsTheSpellingOfTheDisk() throws {
        defer { remove() }
        let name = "u\u{308}.txt"
        try Data().write(to: URL(filePath: "\(home)/Documents").appending(path: name))
        let stored = try FileManager.default.contentsOfDirectory(atPath: "\(home)/Documents")
            .first { $0.hasSuffix(".txt") && $0 != "a.txt" }
        let found = FinderItem(at: "\(home)/documents/\u{dc}.TXT", home: home).path
        #expect(Array(found.utf8) == Array("\(home)/Documents/\(try #require(stored))".utf8))
    }

    @Test func outsideOfTheHomeFolderNothingIsMapped() {
        defer { remove() }
        let path = FinderItem(at: "\(folder.path)/c.txt", home: home).path
        #expect(path.hasSuffix("/c.txt") && !path.isInside(home))
        #expect(FinderItem(at: "/", home: home) == .init(path: "/", isFolder: true))
    }

    @Test func aFolderWithALongerNameIsAnotherOne() {
        remove()
        #expect("/Users/anna".isInside("/Users/anna") && "/Users/anna/a".isInside("/Users/anna"))
        #expect(!"/Users/annabel".isInside("/Users/anna") && !"/Users".isInside("/Users/anna"))
        #expect("/Users".isInside("/"))
        #expect(!"/\u{FC}/a".isInside("/u\u{308}"))
    }
}

/// The restore window for an item from Finder.
@MainActor
struct FinderRestoreTests {
    private let backend = TestBackend()
    private let mac = TestMac()

    private func model(
        _ path: String, isFolder: Bool = false, selection: Selection? = nil
    ) async -> RestoreModel {
        let model = RestoreModel(
            backups: backend, mac: mac, item: .init(path: path, isFolder: isFolder),
            selection: selection)
        await model.load()
        return model
    }

    @Test func aFileShowsAllItsVersions() async throws {
        let model = await model("\(mac.home)/Documents/Contract.pdf")
        let versions = try #require(model.versions)
        #expect(versions.path == "\(mac.home)/Documents/Contract.pdf")
        await versions.load()
        guard case .done(let found) = versions.search else {
            Issue.record("\(versions.search)")
            return
        }
        #expect(!found.versions.isEmpty)
        // Behind it are the backups, with the folder of the file.
        model.closeVersions()
        #expect(model.snapshot?.id == "demo-0" && model.folder == "\(mac.home)/Documents")
        #expect(model.items?.isEmpty == false)
    }

    @Test func aFolderOpensInTheNewestBackupAndStaysInOlderOnes() async throws {
        let letters = "\(mac.home)/Documents/Letters"
        let model = await model(letters, isFolder: true)
        #expect(model.versions == nil && model.snapshot?.id == "demo-0" && model.folder == letters)
        await model.open(try #require(model.snapshots?[3]))
        #expect(model.snapshot?.id == "demo-3" && model.folder == letters)
        #expect(!model.isItemOutside && !model.isFolderMissing)
    }

    @Test func aFolderThatIsNotInTheNewestBackupLeadsToOlderOnes() async throws {
        let old = "\(mac.home)/Old"
        await backend.set(missingFolder: old, in: "demo-0")
        let model = await model(old, isFolder: true)
        #expect(model.isFolderMissing && model.items == nil && !model.canRestore)
        #expect(model.problem == nil && model.folder == old)
        #expect(
            model.missingFolderText(source: "T7").hasPrefix(
                "This folder is not in this backup on “T7”. It may be new"))
        await model.open(try #require(model.snapshots?[1]))
        #expect(!model.isFolderMissing && model.items?.isEmpty == false && model.folder == old)
    }

    @Test(arguments: [true, false])
    func outsideOfWhatIsBackedUpItSaysSo(isFolder: Bool) async {
        let model = await model("/Volumes/Films/a", isFolder: isFolder)
        #expect(model.isItemOutside && model.versions == nil && model.folder == mac.home)
        #expect(
            model.outsideText(source: "T7")
                == "“a” is not in the backups on “T7”, because it is outside the folders that are backed up."
        )
    }

    @Test func whatTheUserHasLeftOutIsNamedAsTheReason() async throws {
        var selection = Selection()
        try selection.leaveOut("\(mac.home)/Downloads", home: mac.home)
        let path = "\(mac.home)/Downloads/a.zip"
        let model = await model(path, selection: selection)
        #expect(
            model.noVersionsText(of: path, source: "T7")
                == "No version of this file was found in the backups on “T7”. It is left out in the settings."
        )
        // It can be in older backups.
        #expect(model.versions != nil)
    }

    @Test func aDiskThatIsNotConnectedKeepsTheItemForTheNextTry() async {
        await backend.set(hasNoDisk: true)
        let model = await model("\(mac.home)/a.txt")
        #expect(model.problem == Explanation(DestinationNotConnected()) && model.versions == nil)
        await backend.set(hasNoDisk: false)
        await model.load()
        #expect(model.problem == nil && model.versions?.path == "\(mac.home)/a.txt")
    }

    private func app() async -> AppModel {
        await backend.set(.idle(.after((.now, .complete(vanished: [])))))
        let app = AppModel(backend: backend, mac: mac)
        await app.refresh()
        return app
    }

    @Test func aRunningRestoreStaysInTheWindow() async throws {
        let app = await app()
        let item = FinderItem(path: "\(mac.home)/a.txt", isFolder: false)
        app.restore.open(item, selection: nil, app.destinations)
        await backend.set(isRestoringForEver: true)
        let restore = try #require(app.restore.model)
        #expect(restore.item == item)
        await restore.load()
        let snapshot = try #require(restore.snapshot)
        let work = Task {
            await restore.restore(["/a"], from: snapshot, into: URL(filePath: "/b"))
        }
        while !restore.isRunning { await Task.yield() }
        app.restore.open(
            .init(path: "\(mac.home)/b.txt", isFolder: false), selection: nil, app.destinations)
        #expect(app.restore.model === restore)
        work.cancel()
        await work.value
        // Closed and opened from the menu, it begins at the top.
        app.restore.close()
        app.restore.open(app.destinations)
        #expect(app.restore.model != nil && app.restore.model?.item == nil)
    }

    /// The home folder is in it, so "not in the backups" would be wrong.
    @Test(arguments: ["/", "/Users"])
    func aFolderAroundTheHomeFolderShowsTheHomeFolder(path: String) async {
        let model = await model(path, isFolder: true)
        #expect(!model.isItemOutside && model.folder == mac.home)
        #expect(model.items?.isEmpty == false)
    }

    /// Then the file may be exactly what was missed.
    @Test func incompleteBackupsAreNamedAsAPossibleReason() async {
        let model = await model("\(mac.home)/a.txt")
        #expect(model.snapshots?.contains { !$0.isComplete } == true)
        let text = model.noVersionsText(of: "\(mac.home)/a.txt", source: "T7")
        #expect(text.contains("It may be new") && text.contains("backups are incomplete"))
    }

    /// Typing the recovery key again takes long, and a list of missing files is nowhere else.
    @Test func whatCannotBeShownAgainStaysInTheWindow() async throws {
        let item = FinderItem(path: "\(mac.home)/a.txt", isFolder: false)
        let place = URL(filePath: "/b")
        let missing = RestoreResult.incomplete(missed: [], reason: nil)
        let app = await app()
        for (work, stays) in [
            (RestoreModel.Work.none, false), (.done(.complete, place), false),
            (.done(missing, place), true), (.stopped(place), true), (.failed("x", nil), true),
        ] {
            let restore = RestoreModel(backups: backend, mac: mac, work: work)
            let choice = RestoreChoice(mac: mac, model: restore, source: app.one)
            choice.open(item, selection: nil, app.destinations)
            #expect((choice.model === restore) == stays, "\(work)")
        }

        app.restore.open(TestBackend())
        let others = app.restore.model
        app.restore.open(item, selection: nil, app.destinations)
        #expect(others != nil && app.restore.model === others)
        app.restore.close()
        app.restore.open(item, selection: nil, app.destinations)
        #expect(app.restore.model?.item == item)
    }

    /// The restore would go on without a window, and quitting would not warn about it.
    @Test func aCallWhileTheUserChoosesAFolderChangesNothing() async throws {
        let app = await app()
        app.restore.open(app.destinations)
        let restore = try #require(app.restore.model)
        await restore.load()
        mac.onPick = {
            app.restore.open(
                .init(path: "/Users/a", isFolder: false), selection: nil, app.destinations)
        }
        restore.pickPlaceAndRestore()
        #expect(app.restore.model === restore && restore.isRunning)
    }
}

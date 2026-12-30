import BackfetchCore
import Foundation
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// What keeps `scripts/try-out.sh` away from real files and from the normal app. Nothing here calls the real
/// Keychain or launchd.
struct TryOutTests {
    private let program: RealProgram
    private var folder: URL { program.folder }
    private var home: URL { folder.appending(path: "home") }

    init() throws { program = try RealProgram(isSetUp: false) }

    private func backend(in folder: URL) throws -> LiveBackend {
        try TestSurroundings(folder: folder, usesRealServices: true).backend()
    }

    @Test func hasNamesOfItsOwn() throws {
        let backend = try backend(in: folder)
        let secrets = try #require(backend.installation.secrets as? KeychainStore)
        #expect(secrets.service == "app.backfetch.try-out")
        #expect(secrets.service != KeychainStore().service)
        #expect(backend.launchJobs.name == "app.backfetch.try-out")
        #expect(backend.launchJobs.launchctl.path == "/bin/launchctl")
        #expect(
            backend.launchJobs.environment == [
                "BACKFETCH_TEST_FOLDER": folder.path, "BACKFETCH_TEST_REAL_SERVICES": "1",
            ])
        for place in [
            backend.installation.root.folder, backend.installation.cacheDirectory,
            backend.launchJobs.folder,
            backend.launchJobs.program, URL(filePath: backend.installation.home),
        ] {
            #expect(place.path.hasPrefix("\(folder.path)/"))
        }
    }

    /// scripts/try-out.sh finds the jobs by this name when it removes them.
    @Test func everyJobHasTheNameToo() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let id = UUID()
        let plist =
            try PropertyListSerialization.propertyList(
                from: backend(in: folder).launchJobs.jobPlist(id), format: nil) as? [String: Any]
        #expect(plist?["Label"] as? String == "app.backfetch.try-out.job.\(id.uuidString)")
    }

    /// The tests must not use the real Keychain and launchd by mistake.
    @Test func testsKeepTheirStandIns() throws {
        let backend = try program.backend()
        #expect(!(backend.installation.secrets is KeychainStore))
        #expect(backend.launchJobs.launchctl == folder.appending(path: "launchctl"))
    }

    @Test func aHomeFolderThatLeadsElsewhereIsRefused() throws {
        let files = FileManager.default
        try files.createSymbolicLink(at: home, withDestinationURL: program.source)
        #expect(throws: NotMadeUp(path: home.path)) { try backend(in: folder) }
        #expect(throws: NotMadeUp.self) { try program.backend() }
        // The job says so too, and makes no backup.
        let job = try program.run("run", UUID().uuidString)
        #expect(job.code != 0 && job.output.contains("made-up files"), "\(job.output)")

        // It could lead somewhere later.
        try files.removeItem(at: home)
        try files.createSymbolicLink(
            at: home, withDestinationURL: folder.appending(path: "nowhere"))
        #expect(throws: NotMadeUp.self) { try backend(in: folder) }

        try files.removeItem(at: home)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        #expect(try backend(in: folder).installation.home == home.path)
    }

    /// With made-up accounts, because the real home folder has another name.
    @Test func aFolderAroundTheRealHomeFolderIsRefused() {
        let test = TestSurroundings(folder: folder)
        for real in ["/x/home", "/x/home/somebody"] {
            #expect(!test.isMadeUp("/x/home", in: "/x", realHome: real))
        }
        #expect(!test.isMadeUp("/x/somebody", in: "/x", realHome: "/y/somebody"))
        for real in ["/x", "/x/homer", "/y"] {
            #expect(test.isMadeUp("/x/home", in: "/x", realHome: real))
        }
    }

    /// The bundle of these tests could not even open the notification center, and would crash.
    @Test @MainActor func showsNoNotifications() async {
        #expect(!Live.showsNotifications)
        let mac = RealMac(home: home.path, showsNotifications: Live.showsNotifications)
        await mac.askToNotify()
        #expect(await mac.mayNotify())
        await mac.notify(Notice(title: "a", text: "b"))
    }
}

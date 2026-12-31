import BackfetchCore
import BackfetchTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct FolderQuestionsTests {
    private let scratch: Scratch
    private var home: String { scratch.path(of: "home") }

    init() throws {
        scratch = try Scratch()
        for folder in [
            ".Trash", ".ssh", "Desktop/deep", "Music/Music",
            "Pictures/Photos Library.photoslibrary",
            "Library/Mail", "Library/Caches", "Library/Containers/com.example.app/Data",
            "Library/Group Containers/group.example",
            "Library/Mobile Documents/iCloud~app/Documents",
        ] {
            try FileManager.default.createDirectory(
                at: scratch.url.appending(path: "home/\(folder)"), withIntermediateDirectories: true
            )
        }
        try scratch.write("x", to: "home/file")
        try FileManager.default.createSymbolicLink(
            atPath: home + "/link", withDestinationPath: "/")
    }

    /// The answers by path, relative to the home folder.
    private func ask(
        _ parts: Set<Selection.Part> = [], system: FileSystem = .real, limit: TimeInterval = 60
    ) throws -> [String: FolderAccess.Answer] {
        let result = try FolderQuestions(home: home, system: system, limit: limit)
            .ask(parts, shouldStop: { nil })
        return Dictionary(
            uniqueKeysWithValues: result.map { (String($0.path.dropFirst(home.count)), $0.answer) })
    }

    private static let files: Set = [
        "", "/.ssh", "/Desktop", "/Library", "/Library/Mobile Documents",
        "/Library/Mobile Documents/iCloud~app", "/Music", "/Music/Music", "/Pictures",
        "/Pictures/Photos Library.photoslibrary",
    ]

    @Test func opensEveryFolderThatMacOSMayProtect() throws {
        let answers = try ask()
        #expect(Set(answers.keys) == Self.files)
        #expect(answers.values.allSatisfy { $0 == .allowed })
        let appData = [
            "/Library/Mail", "/Library/Containers", "/Library/Containers/com.example.app",
            "/Library/Group Containers", "/Library/Group Containers/group.example",
        ]
        #expect(try Set(ask([.appData]).keys) == Self.files.union(appData))
    }

    /// macOS can let us list them all and still refuse some. Otherwise only the first backup would show it.
    @Test func namesARefusedFolderOfASingleApp() throws {
        let system = system(["com.example.app": EPERM, "group.example": EPERM])
        let refused = try ask([.appData], system: system).filter { $0.value != .allowed }
        #expect(
            refused == [
                "/Library/Containers/com.example.app": .refused,
                "/Library/Group Containers/group.example": .refused,
            ])
        #expect(try ask(system: system).values.allSatisfy { $0 == .allowed })
    }

    /// `errors` are the results of opening these folders.
    private func system(_ errors: [String: Int32]) -> FileSystem {
        var system = FileSystem.real
        let open = system.openFolder
        system.openFolder = { path in
            let name = URL(filePath: String(cString: path)).lastPathComponent
            guard let error = errors[name] else { return open(path) }
            errno = error
            return -1
        }
        return system
    }

    @Test func namesEachRefusedFolderAndGoesOn() throws {
        let answers = try ask(
            system: system(["Desktop": EPERM, "Music": EACCES, ".ssh": ENOENT, "Pictures": EDEADLK])
        )
        #expect(answers["/Desktop"] == .refused)
        #expect(answers["/Music"] == .refused)
        #expect(answers["/.ssh"] == nil)
        // Only its list is in iCloud.
        #expect(answers["/Pictures"] == .allowed)
        #expect(answers["/Library/Mobile Documents/iCloud~app"] == .allowed)
    }

    @Test func goesOnAfterAQuestionThatNobodyAnswers() throws {
        let release = DispatchSemaphore(value: 0)
        let isAsking = Mutex(false)
        var system = FileSystem.real
        let open = system.openFolder
        system.openFolder = { path in
            let isDesktop = String(cString: path).hasSuffix("/Desktop")
            // One question at a time.
            #expect(!isAsking.withLock { $0 } || !isDesktop)
            if isDesktop {
                isAsking.withLock { $0 = true }
                release.wait()
            }
            return open(path)
        }
        defer { release.signal() }
        let answers = try ask(system: system, limit: 0.2)
        #expect(answers["/Desktop"] == .unanswered)
        #expect(Set(answers.keys) == Self.files)
        #expect(answers.values.count { $0 != .allowed } == 1)
    }

    @Test func canBeStoppedWhileItWaits() throws {
        let release = DispatchSemaphore(value: 0)
        var system = FileSystem.real
        system.openFolder = { _ in
            release.wait()
            return -1
        }
        defer { release.signal() }
        #expect(throws: RepositoryError.restic(.stopped, reason: "cancelled")) {
            try FolderQuestions(home: home, system: system).ask(
                [], shouldStop: { "cancelled" })
        }
    }
}

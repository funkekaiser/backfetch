import BackfetchCore
import BackfetchTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// With the real restic and a real volume, hidden from Finder and in the folder of the test.
@Suite(
    .ownThreads, .endsHangs, .enabled(VolumeSupport.missing) { await VolumeSupport.isThere() })
struct VolumeTests {
    @Test func showsDayThenTimeThenWhat() async throws {
        let backups = try MadeUpBackups()
        try backups.backUp("2026-12-01 12:00:00", label: "incomplete")
        try backups.write("in the cloud", to: "Library/Mobile Documents/com~apple~CloudDocs/b.txt")
        try backups.backUp("2026-12-29 12:00:00")
        try await backups.withVolume { volume, folder in
            #expect(volume.name == "Backups on T7")
            #expect(volume.state == .mounted(folder, areSomeUnreadable: false))
            let days = try MadeUpBackups.names(in: folder)
            #expect(days == ["2026-12-01", "2026-12-29"])
            let old = folder.appending(path: days[0])
            let time = try #require(try MadeUpBackups.names(in: old).first)
            #expect(time.hasSuffix(" (incomplete)"))
            // Only if the backup has it.
            #expect(
                try MadeUpBackups.names(in: old.appending(path: time))
                    == ["About this backup.txt", "Home Folder"])

            let new = try MadeUpBackups.newest(in: folder)
            #expect(try MadeUpBackups.names(in: new) == ["Home Folder", "iCloud Drive"])
            #expect(
                try readFile(new.appending(path: "Home Folder/Documents/a.txt"))
                    == Data("hello".utf8))
            #expect(try readFile(new.appending(path: "iCloud Drive/b.txt")).count == 12)
            // Sorting by date in Finder needs the date of the backup.
            let modified = try new.resourceValues(forKeys: [.contentModificationDateKey])
            let date = try Date("2026-12-29T12:00:00Z", strategy: .iso8601)
            let shown = try #require(modified.contentModificationDate)
            #expect(abs(shown.timeIntervalSince(date)) < 1)
        }
        #expect(try backups.leftovers() == [])
    }

    /// The only extra file on the volume, and only where something is wrong.
    @Test func saysWhatIsWrongInATextFile() async throws {
        let backups = try MadeUpBackups()
        try backups.backUp("2026-12-01 12:00:00", label: "incomplete")
        let volume = backups.volume(lastAttempt: {
            let start = Date(timeIntervalSince1970: 1_796_126_400.5)
            return .init(
                start: start, end: start + 60,
                outcome: .incomplete(
                    missed: [
                        .init(path: "\(backups.home.path)/Süd.txt", reason: "Broken.", isOurs: true)
                    ]))
        })
        try await backups.withVolume(volume) { _, folder in
            let time = try MadeUpBackups.newest(in: folder)
            let file = time.appending(path: "About this backup.txt")
            let text = String(decoding: try readFile(file), as: UTF8.self)
            // The mark at the beginning tells programs which letters these are.
            #expect(text.hasPrefix("\u{FEFF}This backup is incomplete."))
            #expect(text.contains("It has no “iCloud Drive”."))
            #expect(text.contains("Home Folder/Süd.txt\nBroken.\n"), "\(text)")
            #expect(
                try MadeUpBackups.names(in: time.appending(path: "Home Folder")) == ["Documents"])
        }
    }

    /// Everything that a Mac disk can hold and that a copy has to keep. Also fails if a new restic writes its lists
    /// in another way.
    @Test func showsFilesAsTheyAre() async throws {
        let backups = try MadeUpBackups()
        let folder = backups.home.appending(path: "Documents")
        let names = [
            "ü é", "Icon\r", "line\nbreak", #"$HOME *?[x]"\!#"#, " space ", "日本", "🐶", "-n",
            "narrow\u{202F}space", "._alone", String(repeating: "x", count: 250),
        ]
        for name in names { try backups.write("this is \(name)", to: "Documents/\(name)") }
        try backups.write("", to: "Documents/empty")
        try backups.write("#!/bin/sh", to: "Documents/program")
        try backups.write("secret", to: "Documents/unreadable")
        let path = folder.path
        #expect(chmod("\(path)/program", 0o755) == 0)
        #expect(symlink("../nowhere ü", "\(path)/link") == 0)
        let file = folder.appending(path: "a.txt")
        try setAttribute("com.apple.ResourceFork", Data(repeating: 7, count: 300_000), on: file)
        try setAttribute("large", Data((0..<100_000).map { UInt8($0 % 251) }), on: file)
        try setAttribute("ü", Data(), on: file)
        try setAttribute("on a folder", Data([1]), on: folder)
        let date = Date(timeIntervalSince1970: 1_000_000_000.25)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        #expect(chmod("\(path)/unreadable", 0o400) == 0)
        try backups.backUp()

        try await backups.withVolume { _, volume in
            let copy = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder/Documents")
            let shown = try MadeUpBackups.names(in: copy).filter {
                !$0.hasPrefix("._") || $0 == "._alone"
            }
            #expect(try shown == MadeUpBackups.names(in: folder))
            for name in shown where name != "link" {
                let (original, copy) = (folder.path + "/" + name, copy.path + "/" + name)
                #expect(
                    try readFile(URL(filePath: copy)) == readFile(URL(filePath: original)),
                    "\(name)")
            }
            #expect(
                try FileManager.default.destinationOfSymbolicLink(atPath: copy.path + "/link")
                    == "../nowhere ü")
            #expect(access(copy.path + "/program", X_OK) == 0)
            #expect(access(copy.path + "/empty", X_OK) != 0)
            #expect(try attributes(of: copy.appending(path: "a.txt")) == attributes(of: file))
            #expect(try attributes(of: copy)["on a folder"] == Data([1]))
            let modified = try copy.appending(path: "a.txt")
                .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            #expect(modified == date)

            // As a program copies it.
            let target = backups.scratch.url.appending(path: "copied.txt")
            try FileManager.default.copyItem(at: copy.appending(path: "a.txt"), to: target)
            #expect(try attributes(of: target) == attributes(of: file))
        }
    }

    /// Finder draws only the colour, and programs can set a tag without it.
    @Test func showsTheColourOfATag() async throws {
        let backups = try MadeUpBackups()
        let folder = backups.home.appending(path: "Documents")
        let tags = try PropertyListSerialization.data(
            fromPropertyList: ["No colour", "Blue\n4"], format: .binary, options: 0)
        try setAttribute("com.apple.metadata:_kMDItemUserTags", tags, on: folder)
        try backups.backUp()
        try await backups.withVolume { _, volume in
            let copy = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder/Documents")
            let values = try copy.resourceValues(forKeys: [.tagNamesKey, .labelNumberKey])
            #expect(values.tagNames == ["No colour", "Blue"])
            #expect(values.labelNumber == 4)
        }
    }

    /// macOS takes "._X" for the attributes of "X". One that is shown would give "X" wrong ones.
    @Test func hidesFilesThatLookLikeAttributes() async throws {
        let backups = try MadeUpBackups()
        let folder = backups.home.appending(path: "Documents")
        try backups.write("real", to: "Documents/._a.txt")
        try backups.write("b", to: "Documents/b.txt")
        try setAttribute("x", Data([1]), on: folder.appending(path: "b.txt"))
        try backups.write("real", to: "Documents/._b.txt")
        try backups.backUp()
        try await backups.withVolume { _, volume in
            let copy = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder/Documents")
            #expect(try namesOfTheSystem(in: copy) == [".", "..", "._b.txt", "a.txt", "b.txt"])
            let error = #expect(throws: POSIXFailure.self) {
                try readFile(copy.appending(path: "._a.txt"))
            }
            #expect(error?.code == ENOENT)
            #expect(try attributes(of: copy.appending(path: "a.txt")) == [:])
            #expect(try attributes(of: copy.appending(path: "b.txt")) == ["x": Data([1])])
        }
    }

    /// The log of the system is open to others, and restic names files.
    @Test(arguments: [
        (RepositoryError.restic(.other(1), reason: "secret.txt"), "restic: other(1)"),
        (.restic(.stopped, reason: "secret.txt"), "restic: stopped"),
        (.noAnswer(reason: "secret.txt"), "no answer"),
        (.unexpectedOutput("secret.txt"), "unexpected output"),
        (.damaged("secret.txt"), "RepositoryError"),
    ])
    func publiclyOnlyTheKindOfAFailureIsLogged(error: RepositoryError, kind: String) {
        #expect(VolumeRepository.kind(of: error) == kind)
    }

    /// macOS asks for a long list in hundreds of parts, and everything else waits while one is made.
    @Test func makesTheListOfAFolderOnlyOnce() {
        let folder = VolumeNode(
            id: 0, name: Data(), parent: nil, entry: .ours(.folder, modified: .now))
        let jobs = VolumeJobs(lock: NSCondition())
        let runner = ResticRunner(
            executable: URL(filePath: "/nowhere"), repository: "", password: "",
            cacheDirectory: URL(filePath: "/nowhere"))
        let tree = VolumeTree(
            snapshots: [], repository: VolumeRepository(Repository(restic: runner)), jobs: jobs,
            listLimit: .seconds(300))
        func child(_ name: String) -> VolumeNode {
            VolumeNode(
                id: 1, name: Data(name.utf8), parent: folder, entry: .ours(.file, modified: .now))
        }
        func place(_ list: [VolumeNode]) -> UnsafePointer<VolumeNode>? {
            list.withUnsafeBufferPointer(\.baseAddress)
        }
        folder.setChildren([child("a"), child("b")])
        let first = tree.list(folder)
        let second = tree.list(folder)
        #expect(place(first) == place(second))
        folder.setChildren([child("c")])
        #expect(tree.list(folder).map(\.name) == [Data("c".utf8)])
    }

    /// A disk allows names that are three times as long as in NFS. One would hide the whole folder.
    @Test func shortensNamesThatAreTooLong() async throws {
        let backups = try MadeUpBackups()
        let long = String(repeating: "日", count: 200)
        try backups.write("1", to: "Documents/\(long)1.txt")
        try backups.write("2", to: "Documents/\(long)2.txt")
        try backups.backUp()
        try await backups.withVolume { _, volume in
            let copy = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder/Documents")
            let names = try MadeUpBackups.names(in: copy)
            #expect(names.count == 3)
            #expect(names.filter { $0.hasSuffix(".txt") }.count == 3)
            let contents = try names.map { try readFile(copy.appending(path: $0)) }
            #expect(Set(contents) == [Data("1".utf8), Data("2".utf8), Data("hello".utf8)])
        }
    }

    // MARK: - The volume

    @Test(arguments: [
        "T7", "a/b:c", "🐶 & 100% #", "me@my-server", "what?", "[a] <b>",
        String(repeating: "ü", count: 300),
    ])
    func hasItsNameEverywhere(place: String) async throws {
        let backups = try MadeUpBackups()
        try backups.backUp()
        try await backups.withVolume(backups.volume(place: place)) { volume, folder in
            let values = try folder.resourceValues(forKeys: [
                .volumeNameKey, .volumeURLForRemountingKey, .volumeIsReadOnlyKey,
                .volumeIsBrowsableKey,
            ])
            #expect(values.volumeName == volume.name)
            // Finder shows the server of this address in the sidebar.
            let server = values.volumeURLForRemounting?.host(percentEncoded: false)
            let plain = volume.name.replacing("@", with: " at ").replacing("?", with: "")
            #expect(server == plain)
            #expect(values.volumeIsReadOnly == true)
            #expect(values.volumeIsBrowsable == false)
            #expect(try MadeUpBackups.names(in: folder).count == 1)
            #expect(throws: (any Error).self) {
                try Data().write(to: folder.appending(path: "new"))
            }
        }
    }

    @Test func twoAtTheSameTime() async throws {
        let (first, second) = (try MadeUpBackups(), try MadeUpBackups())
        try first.backUp()
        try second.write("second", to: "Documents/a.txt")
        try second.backUp()
        try await first.withVolume { _, one in
            try await second.withVolume { _, two in
                let path = "Home Folder/Documents/a.txt"
                let a = try readFile(MadeUpBackups.newest(in: one).appending(path: path))
                let b = try readFile(MadeUpBackups.newest(in: two).appending(path: path))
                #expect([a, b] == [Data("hello".utf8), Data("second".utf8)])
            }
            #expect(try MadeUpBackups.names(in: one).count == 1)
        }
    }

    /// In the first try, the server had too many open files. Reads then waited, and the volume could not be ejected.
    @Test func canBeEjectedAfterReadingManyFiles() async throws {
        let backups = try MadeUpBackups()
        let count = 300
        for number in 1...count { try backups.write("\(number)", to: "Pictures/\(number).jpg") }
        try backups.backUp()
        let volume = backups.volume()
        let folder = try await volume.startWithAccess()
        let pictures = try MadeUpBackups.newest(in: folder).appending(path: "Home Folder/Pictures")
        for number in 1...count {
            #expect(
                try readFile(pictures.appending(path: "\(number).jpg")) == Data("\(number)".utf8))
        }
        // As Finder does it, without force.
        let result = try Tool.run(
            URL(filePath: "/usr/sbin/diskutil"), ["unmount", folder.path], timeout: 60)
        #expect(result.code == 0, "\(result.output) \(result.errors)")
        try await waitUntil(seconds: 60) { volume.state == .stopped }
        #expect(try backups.leftovers() == [])
        // And once more.
        try await backups.withVolume(volume) { _, folder in
            let days = try MadeUpBackups.names(in: folder)
            #expect(days.count == 1)
        }
    }

    /// Like in Finder. Nothing is forced, and whoever has something open can go on reading.
    @Test func isNotEjectedWhileAProgramUsesIt() async throws {
        let backups = try MadeUpBackups()
        try backups.backUp()
        let volume = backups.volume()
        let folder = try await volume.startWithAccess()
        let file = try MadeUpBackups.newest(in: folder)
            .appending(path: "Home Folder/Documents/a.txt")
        let program = Process()
        program.executableURL = URL(filePath: "/bin/sleep")
        program.arguments = ["600"]
        let input = try FileHandle(forReadingFrom: file)
        program.standardInput = input
        try program.run()
        try input.close()
        await #expect(throws: BackupsInUse(volume: "Backups on T7", program: nil)) {
            try await volume.eject()
        }
        #expect(volume.folder == folder)
        #expect(try readFile(file) == Data("hello".utf8))

        program.terminate()
        program.waitUntilExit()
        try await volume.eject()
        #expect(volume.folder == nil && !NFSMount.isMounted(folder))
        #expect(try backups.leftovers() == [])
        // It is fine if it is gone.
        try await volume.eject()
    }

    @Test(arguments: [
        ("/System/Applications/Preview.app/Contents/MacOS/Preview", "Preview"),
        ("/Applications/A.app/Contents/Frameworks/B.app/Contents/MacOS/B", "A"),
        ("/usr/bin/tail", nil),
    ])
    func namesOnlyAppsThatTheUserKnows(path: String, name: String?) {
        #expect(BackupVolume.appName(inPath: path) == name)
    }

    @Test func nobodyElseCanConnect() async throws {
        let backups = try MadeUpBackups()
        try backups.backUp()
        try await backups.withVolume { volume, _ in
            let port = try #require(volume.port)
            #expect(connection(to: port) == nil)
        }
    }

    /// Otherwise another program could take the port over, and macOS would send the secret to it.
    @Test func nobodyCanGetBetweenMacOSAndTheServer() throws {
        let backups = try MadeUpBackups()
        try backups.backUp()
        let server = try backups.server()
        let end = DispatchSemaphore(value: 0)
        server.start { end.signal() }
        defer {
            server.disconnect()
            end.wait()
        }
        // One that only asks for nothing, one that never finishes, one that guesses, and more than have a place.
        let first = try #require(connection(to: server.port))
        defer { close(first) }
        #expect(try answer(from: first, to: 0, [], user: getuid()) == 0)
        let slow = try #require(connection(to: server.port))
        defer { close(slow) }
        #expect(send(slow, [0x80, 0], 2, 0) == 2)
        let guessing = try #require(connection(to: server.port))
        defer { close(guessing) }
        let guess = Array(repeating: UInt8(0), count: server.rootHandle.count)
        try call(1, guess, user: getuid(), from: guessing)
        #expect(isEnded(guessing))
        for _ in 0..<20 { close(try #require(connection(to: server.port))) }

        let thief = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(thief) }
        var on: Int32 = 1
        setsockopt(thief, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        #expect(withAddress(of: server.port) { bind(thief, $0, $1) } == -1)
        #expect(errno == EADDRINUSE)

        let folder = try VolumeFolder(name: "Volume", in: backups.volumes)
        defer { folder.remove() }
        try NFSMount.mount(
            name: "Volume", port: server.port, root: server.rootHandle, at: folder.mountPoint,
            isHidden: true)
        let file = try MadeUpBackups.newest(in: folder.mountPoint)
            .appending(path: "Home Folder/Documents/a.txt")
        #expect(try readFile(file) == Data("hello".utf8))
        // Now only macOS is left.
        #expect(isEnded(first))
        #expect(isEnded(slow))
        #expect(connection(to: server.port) == nil)
    }

    /// The first message can come in pieces, and the next one directly behind it.
    @Test func takesMessagesInPieces() throws {
        let backups = try MadeUpBackups()
        let server = try backups.server()
        server.start {}
        defer { server.disconnect() }
        let client = try #require(connection(to: server.port))
        defer { close(client) }
        let message = callMessage(1, server.rootHandle, user: getuid())
        let both = message + message
        for part in [both[..<3], both[3..<50], both[50..<(message.count + 9)]] {
            #expect(send(client, Array(part), part.count, 0) == part.count)
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(try receiveAnswer(from: client) == 0)
        let rest = Array(both[(message.count + 9)...])
        #expect(send(client, rest, rest.count, 0) == rest.count)
        #expect(try receiveAnswer(from: client) == 0)
    }

    @Test func aConnectionThatNeverReadsHoldsNothingUp() async throws {
        let backups = try MadeUpBackups()
        let server = try backups.server()
        server.start {}
        let client = try #require(connection(to: server.port))
        let message = callMessage(1, server.rootHandle, user: getuid())
        // Until the server ends it, because its answers do not fit any more.
        let isEnded = Mutex(false)
        Thread.detachNewThread {
            while send(client, message, message.count, 0) == message.count {}
            isEnded.withLock { $0 = true }
        }
        do {
            try await waitUntil(seconds: 60) { isEnded.withLock { $0 } }
        } catch {
            shutdown(client, SHUT_RDWR)
            throw error
        }
        server.disconnect()
        close(client)
    }

    /// Whoever is quicker than macOS, or gets hold of the handle, must not see anything.
    @Test func theServerRefusesStrangersAndChanges() throws {
        let backups = try MadeUpBackups()
        let jobs = VolumeJobs(lock: NSCondition())
        let server = try VolumeServer(
            jobs: jobs,
            tree: VolumeTree(
                snapshots: [], repository: VolumeRepository(backups.repository), jobs: jobs,
                listLimit: .seconds(300)),
            contents: VolumeContents(
                folder: backups.scratch.url, repository: VolumeRepository(backups.repository),
                jobs: jobs,
                freeSpace: { 0 }))
        server.start {}
        defer { server.disconnect() }
        let client = try #require(connection(to: server.port))
        defer { close(client) }

        let root = server.rootHandle
        let guess = Array(repeating: UInt8(0), count: root.count)
        let (list, write) = (UInt32(16), UInt32(7))
        #expect(try answer(from: client, to: list, root, user: getuid()) == 0)
        #expect(try answer(from: client, to: list, guess, user: getuid()) == 10001)
        #expect(try answer(from: client, to: list, root, user: getuid() + 1) == 13)
        #expect(try answer(from: client, to: list, root, user: 0) == 13)
        #expect(try answer(from: client, to: list, root, user: nil) == 13)
        #expect(try answer(from: client, to: write, root, user: getuid()) == 30)
        // Only one, ever.
        #expect(connection(to: server.port) == nil)
    }

    @Test func removesWhatACrashHasLeft() async throws {
        let backups = try MadeUpBackups()
        try backups.backUp()
        // A folder without a lock on it, as the system leaves it.
        try backups.scratch.write(
            "x", to: "volumes/\(UUID().uuidString)/contents/\(UUID().uuidString)")
        try backups.scratch.write("x", to: "volumes/not ours")
        try await backups.withoutLeftovers(except: ["not ours"]) {
            let volume = backups.volume()
            let folder = try await volume.startWithAccess()
            // The one of a running program stays.
            try VolumeFolder.removeLeftovers(in: backups.volumes)
            #expect(try MadeUpBackups.names(in: folder).count == 1)
            try await volume.stop()
        }
    }

    // MARK: - restic

    @Test func readsTheBeginningOfALargeFileAtOnce() async throws {
        let backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 30)
        try backups.backUp()
        try await backups.withVolume { _, volume in
            let path = "Documents/large"
            let copy = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder/\(path)")
            #expect(try readFile(copy) == readFile(backups.home.appending(path: path)))
        }
    }

    @Test func refusesAFileThatDoesNotFit() async throws {
        let backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 5)
        try backups.backUp()
        let volume = backups.volume(freeSpace: { 4_000_000 })
        try await backups.withVolume(volume) { _, folder in
            let copy = try MadeUpBackups.newest(in: folder).appending(path: "Home Folder/Documents")
            let error = #expect(throws: POSIXFailure.self) {
                try readFile(copy.appending(path: "large"))
            }
            #expect(error?.code == ENOSPC)
            #expect(try readFile(copy.appending(path: "a.txt")) == Data("hello".utf8))
        }
    }

    /// The volume has to give way before a backup does.
    @Test func stopsFetchingWhenTheDiskGetsFull() async throws {
        #expect(BackupVolume.reserve > DownloadPlan.floor)
        var backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 30)
        try backups.backUp()
        backups.runner = try backups.steppingIn(
            """
            case "$*" in *" dump "*)
              for i in $(seq 300); do
                head -c 50000 /dev/zero >> "$target"; touch "$folder/begun"; sleep 0.1
              done
              exit 0 ;;
            esac
            """)
        let begun = backups.scratch.url.appending(path: "begun").path
        // Somebody else needs the space as soon as the file is coming.
        let volume = backups.volume(freeSpace: {
            FileManager.default.fileExists(atPath: begun) ? -1 : 1_000_000_000
        })
        try await backups.withVolume(volume) { _, folder in
            let copy = try MadeUpBackups.newest(in: folder)
                .appending(path: "Home Folder/Documents/large")
            let error = #expect(throws: POSIXFailure.self) { try readFile(copy) }
            #expect(error?.code == ENOSPC)
        }
    }

    /// How many files were read. A class, because Swift 6.3 does not let several tasks use a local mutex.
    private final class Done: Sendable {
        let count = Mutex(0)
    }

    /// A program may have 256 open files, and a backup in the same one needs some of them.
    @Test func neverHasMoreThanAHundredFilesOpen() async throws {
        let backups = try MadeUpBackups()
        // Such a size tells the files from those of other tests.
        let size = 7919
        for folder in 1...12 {
            for number in 1...40 {
                try backups.write(
                    String(repeating: "x", count: size), to: "Pictures/\(folder)/\(number)")
            }
        }
        try backups.backUp()
        func openFiles() -> Int {
            (0..<getdtablesize()).count {
                var info = stat()
                // Ours have no name any more.
                return fstat($0, &info) == 0 && info.st_size == size && info.st_nlink == 0
            }
        }
        try await backups.withVolume { _, volume in
            let pictures = try MadeUpBackups.newest(in: volume)
                .appending(path: "Home Folder/Pictures")
            let done = Done()
            let most = try await withThrowingTaskGroup(of: Int.self) { group in
                for folder in 1...12 {
                    for number in [1, 40] {
                        group.addTask {
                            try await onOwnThread { _ in
                                defer { done.count.withLock { $0 += 1 } }
                                return try readFile(
                                    pictures.appending(path: "\(folder)/\(number)")
                                ).count
                            }
                        }
                    }
                }
                var most = 0
                while done.count.withLock({ $0 }) < 24 {
                    most = max(most, openFiles())
                    try await Task.sleep(for: .milliseconds(20))
                }
                for try await count in group { #expect(count == size) }
                return max(most, openFiles())
            }
            #expect((1...100).contains(most))
        }
    }

    /// macOS removes a volume whose server says nothing for some seconds.
    @Test func staysWhileResticIsSlow() async throws {
        var backups = try MadeUpBackups()
        try backups.backUp()
        backups.runner = try backups.steppingIn(#"case "$*" in *" restore "*) sleep 25 ;; esac"#)
        try await backups.withVolume { volume, folder in
            let time = try MadeUpBackups.newest(in: folder)
            let file = time.appending(path: "Home Folder/Documents/a.txt")
            #expect(try readFile(file) == Data("hello".utf8))
            #expect(volume.state == .mounted(folder, areSomeUnreadable: false))
        }
    }

    /// With "try later", macOS asks again only after a while. The error must still be there then.
    /// "ls" looks whether a backup has iCloud Drive, when the folder of its time is opened.
    @Test(arguments: ["ls", "tree", "restore", "dump"])
    func aHangingResticIsAnErrorInTheEnd(command: String) async throws {
        var backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 3)
        try backups.backUp()
        backups.runner = try backups.steppingIn(
            #"case "$*" in *" \#(command) "*) echo x >> "$folder/starts"; exec sleep 600 ;; esac"#)
        try await backups.withVolume(backups.volume(patience: 8)) { volume, folder in
            let home = try MadeUpBackups.newest(in: folder).appending(path: "Home Folder")
            let name = command == "dump" ? "large" : "a.txt"
            let result = Mutex<Int32?>(nil)
            Thread.detachNewThread {
                var code: Int32 = 0
                do {
                    _ = try readFile(home.appending(path: "Documents/\(name)"))
                } catch {
                    code = (error as? POSIXFailure)?.code ?? -1
                }
                result.withLock { $0 = code }
            }
            try await waitUntil(seconds: 150) { result.withLock { $0 != nil } }
            #expect(result.withLock { $0 } == EIO)
            #expect(volume.state == .mounted(folder, areSomeUnreadable: false))
        }
        let starts = try Data(contentsOf: backups.scratch.url.appending(path: "starts"))
        #expect(starts.count == 2, "only one start of restic")
    }

    /// The other files have to stay readable, and a damaged one must never look shorter or empty.
    @Test func damagedFilesCannotBeRead() async throws {
        var backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 5)
        try backups.write("damaged", to: "Documents/b.txt")
        try backups.backUp()
        // Whenever these are fetched, restic writes something else than what it should, or fails.
        backups.runner = try backups.steppingIn(
            """
            case "$*" in
              *" dump "*/large) printf 'too short' > "$target"; exit 0 ;;
              *" dump "*/b.txt) printf 'damaged' > "$target"; exit 1 ;;
              *" restore "*) "$restic" "$@"; exit 1 ;;
            esac
            """)
        try await backups.withVolume { _, volume in
            let copy = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder/Documents")
            for name in ["large", "b.txt"] {
                let error = #expect(throws: POSIXFailure.self) {
                    try readFile(copy.appending(path: name))
                }
                #expect(error?.code == EIO)
            }
            #expect(try readFile(copy.appending(path: "a.txt")) == Data("hello".utf8))
        }
    }

    @Test func aRemovedBackupIsAnError() async throws {
        let backups = try MadeUpBackups()
        let id = try backups.backUp()
        try await backups.withVolume(backups.volume(listLimit: .zero)) { _, volume in
            let time = try MadeUpBackups.newest(in: volume)
            let documents = time.appending(path: "Home Folder/Documents")
            #expect(try MadeUpBackups.names(in: documents) == ["a.txt"])
            let (exit, lines) = try backups.repository.output(["forget", "--prune", id])
            try Repository.throwIfFailed(exit, lines)
            #expect(throws: POSIXFailure.self) {
                try readFile(documents.appending(path: "a.txt"))
            }
        }
    }

    @Test func showsNewBackups() async throws {
        let backups = try MadeUpBackups()
        let id = try backups.backUp("2026-12-01 12:00:00", label: "other")
        try await backups.withVolume(backups.volume(listLimit: .zero)) { _, volume in
            #expect(try MadeUpBackups.names(in: volume) == ["2026-12-01"])
            // The label of a backup changes its ID.
            try backups.repository.label(snapshotID: id, with: "complete")
            try backups.backUp("2026-12-29 12:00:00")
            // macOS itself remembers a list for up to a minute.
            try await waitUntil(seconds: 120) {
                try MadeUpBackups.names(in: volume) == ["2026-12-01", "2026-12-29"]
            }
            let old = volume.appending(path: "2026-12-01")
            try await waitUntil(seconds: 120) {
                try MadeUpBackups.names(in: old).allSatisfy { !$0.contains("incomplete") }
            }
            let time = try #require(try MadeUpBackups.names(in: old).first)
            let file = old.appending(path: "\(time)/Home Folder/Documents/a.txt")
            #expect(try readFile(file) == Data("hello".utf8))
            // It was finished meanwhile, so there is nothing to say about it any more.
            #expect(try MadeUpBackups.names(in: old.appending(path: time)) == ["Home Folder"])
        }
    }

    @Test func needsNoLockAndAtMostThreeProcesses() async throws {
        var backups = try MadeUpBackups()
        for number in 1...12 { try backups.write("\(number)", to: "\(number)/file") }
        try backups.backUp()
        backups.runner = try backups.steppingIn(
            """
            mkdir -p "$folder/running"; touch "$folder/running/$$"
            ls "$folder/running" | wc -l >> "$folder/counts"
            ls "$folder/repo/locks" >> "$folder/locks"
            sleep 0.3
            "$restic" "$@"; code=$?
            rm "$folder/running/$$"
            exit $code
            """)
        try await backups.withVolume { _, volume in
            let home = try MadeUpBackups.newest(in: volume).appending(path: "Home Folder")
            try await withThrowingTaskGroup(of: Data.self) { group in
                for number in 1...12 {
                    group.addTask {
                        try await onOwnThread { _ in
                            try readFile(home.appending(path: "\(number)/file"))
                        }
                    }
                }
                for try await data in group { #expect(!data.isEmpty) }
            }
        }
        let folder = backups.scratch.url
        let counts = try String(contentsOf: folder.appending(path: "counts"), encoding: .utf8)
            .split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let most = try #require(counts.max())
        #expect((2...3).contains(most))
        #expect(try Data(contentsOf: folder.appending(path: "locks")).isEmpty)
    }

    /// The disk or the connection is gone, and restic does not end.
    @Test func canBeRemovedWhileResticHangs() async throws {
        var backups = try MadeUpBackups()
        try backups.backUp()
        backups.runner = try backups.steppingIn(
            #"case "$*" in *" tree "*) touch "$folder/hangs"; exec sleep 600 ;; esac"#)
        let volume = backups.volume()
        let folder = try await volume.startWithAccess()
        let home = try MadeUpBackups.newest(in: folder).appending(path: "Home Folder")
        async let result = onOwnThread { _ in
            open(home.appending(path: "Documents/a.txt").path, O_RDONLY)
        }
        let hangs = backups.scratch.url.appending(path: "hangs").path
        try await waitUntil { FileManager.default.fileExists(atPath: hangs) }
        // Everything else still works.
        #expect(try MadeUpBackups.names(in: folder).count == 1)
        try await volume.stop()
        #expect(try await result == -1)
        #expect(volume.state == .stopped)
        #expect(try backups.leftovers() == [])
    }

    /// As with a server that no longer answers. macOS itself would wait until the read ends, which can take minutes.
    @Test func ejectingGivesUpWhileAReadHangs() async throws {
        var backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 3)
        try backups.backUp()
        backups.runner = try backups.steppingIn(
            #"case "$*" in *" dump "*) touch "$folder/hangs"; exec sleep 600 ;; esac"#)
        let volume = backups.volume(patience: 300)
        let folder = try await volume.startWithAccess()
        let large = try MadeUpBackups.newest(in: folder)
            .appending(path: "Home Folder/Documents/large")
        async let result = onOwnThread { _ in (try? readFile(large)) == nil }
        let hangs = backups.scratch.url.appending(path: "hangs").path
        try await waitUntil { FileManager.default.fileExists(atPath: hangs) }
        for _ in 1...2 {
            let start = ContinuousClock.now
            await #expect(throws: BackupsInUse.self) { try await volume.eject() }
            #expect(start.duration(to: .now) < .seconds(100))
            #expect(volume.folder == folder)
        }
        // Nothing has changed for all others.
        let small = large.deletingLastPathComponent().appending(path: "a.txt")
        #expect(try readFile(small) == Data("hello".utf8))
        try await volume.stop()
        #expect(try await result)
        #expect(volume.folder == nil && !NFSMount.isMounted(folder))
        #expect(try backups.leftovers() == [])
    }

    /// Without a word, the user would take the others for all there are.
    @Test func aBackupThatBecomesUnreadableDoesNotDisappear() async throws {
        let backups = try MadeUpBackups()
        let ids = try ["2026-12-01 12:00:00", "2026-12-02 12:00:00"].map { try backups.backUp($0) }
        let days = ["2026-12-01", "2026-12-02"]
        try await backups.withVolume(backups.volume(listLimit: .zero)) { volume, folder in
            #expect(try MadeUpBackups.names(in: folder) == days && !volume.areSomeDamaged)
            for id in ids.reversed() {
                let file = backups.scratch.url.appending(path: "repo/snapshots/\(id)")
                // In one step. Between two, the backup would be gone, and the volume is right not to show it then.
                try Data("damaged".utf8).write(to: file, options: .atomic)
                try? FileManager.default.removeItem(at: backups.runner.cacheDirectory)
                try await waitUntil(seconds: 150) {
                    _ = try MadeUpBackups.names(in: folder)
                    return volume.areSomeDamaged
                }
                // Longer than macOS remembers a list.
                let end = ContinuousClock.now + .seconds(id == ids[0] ? 65 : 0)
                while ContinuousClock.now < end {
                    #expect(try MadeUpBackups.names(in: folder) == days)
                    try await Task.sleep(for: .seconds(1))
                }
            }
            // One that was removed on purpose does.
            try FileManager.default.removeItem(
                at: backups.scratch.url.appending(path: "repo/snapshots/\(ids[0])"))
            try await waitUntil(seconds: 150) { try MadeUpBackups.names(in: folder) == [days[1]] }
        }
    }

    /// macOS can connect the same disk as "T7 1" the next time.
    @Test func goesOnIfTheDiskIsAtAnotherPlace() async throws {
        let backups = try MadeUpBackups()
        try backups.scratch.writeRandomFile("home/Documents/large", megabytes: 3)
        try backups.write("deep", to: "Documents/Folder/b.txt")
        try backups.backUp()
        let new = backups.scratch.url.appending(path: "repo 1")
        let volume = backups.volume(renew: { old in
            if old.restic.repository == new.path { return nil }
            var repository = old
            repository.restic.repository = new.path
            return repository
        })
        for name in ["large", "a.txt", "Folder/b.txt"] {
            try await backups.withVolume(volume) { _, folder in
                let documents = try MadeUpBackups.newest(in: folder)
                    .appending(path: "Home Folder/Documents")
                #expect(try MadeUpBackups.names(in: documents).count == 3)
                let old = backups.scratch.url.appending(path: "repo")
                try FileManager.default.moveItem(at: old, to: new)
                let original = backups.home.appending(path: "Documents/\(name)")
                #expect(
                    try readFile(documents.appending(path: name)) == Data(contentsOf: original),
                    "\(name)")
                try FileManager.default.moveItem(at: new, to: old)
            }
        }
    }

    /// The label of a backup changes its ID. If somebody looks into it just before, that must not count for the new one.
    @Test func aNewLabelMakesABackupReadableAtOnce() async throws {
        let backups = try MadeUpBackups()
        let id = try backups.backUp(label: "other")
        let jobs = VolumeJobs(lock: NSCondition())
        let tree = VolumeTree(
            snapshots: try backups.repository.snapshots(),
            repository: VolumeRepository(backups.repository), jobs: jobs, listLimit: .zero)
        try backups.repository.label(snapshotID: id, with: "complete")
        let time = try #require(tree.root.children.first?.children.first)
        func hasFailed() -> Bool {
            if case .failed = tree.load(time) { true } else { false }
        }
        try await waitUntil(seconds: 60) { jobs.lock.withLock { hasFailed() } }
        try await waitUntil(seconds: 60) {
            jobs.lock.withLock {
                tree.updateListIfNeeded(isShown: true)
                return !time.name.contains(Data("incomplete".utf8))
            }
        }
        #expect(jobs.lock.withLock { !hasFailed() })
    }

    /// Whoever reads "no backups yet" does not look for damage.
    @Test func onlyDamagedBackupsAreNotTheSameAsNone() async throws {
        let backups = try MadeUpBackups()
        let file = backups.scratch.url.appending(path: "repo/snapshots/\(try backups.backUp())")
        try FileManager.default.removeItem(at: file)
        try Data("damaged".utf8).write(to: file)
        await #expect(throws: UnreadableBackups(others: [])) { try await backups.volume().start() }
    }

    @Test func withoutBackupsOrDiskThereIsAnAnswer() async throws {
        let backups = try MadeUpBackups()
        await #expect(throws: NoBackupsYet()) { try await backups.volume().start() }
        #expect(!FileManager.default.fileExists(atPath: backups.volumes.path))
        try backups.backUp()
        try FileManager.default.removeItem(at: backups.scratch.url.appending(path: "repo"))
        let volume = backups.volume()
        await #expect(throws: RepositoryError.self) { try await volume.start() }
        #expect(volume.state == .stopped)
        #expect(!FileManager.default.fileExists(atPath: backups.volumes.path))
    }
}

extension MadeUpBackups {
    fileprivate func withoutLeftovers(
        except names: [String], _ body: () async throws -> Void
    ) async throws {
        try await body()
        #expect(try leftovers() == names)
    }

    /// The real restic behind a script that can step in. `$target` is the file for "dump".
    fileprivate func steppingIn(_ script: String) throws -> ResticRunner {
        try scratch.fakeRestic(
            """
            restic='\(scratch.restic().executable.path)'
            folder='\(scratch.url.path)'
            previous=; target=
            for argument in "$@"; do
              if [ "$previous" = --target ]; then target=$argument; fi
              previous=$argument
            done
            \(script)
            exec "$restic" "$@"
            """)
    }
}

/// Also those that Foundation leaves out.
private func namesOfTheSystem(in folder: URL) throws -> [String] {
    guard let stream = opendir(folder.path) else { throw POSIXFailure("opendir") }
    defer { closedir(stream) }
    var names: [String] = []
    while let entry = readdir(stream) {
        names.append(
            withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            })
    }
    return names.sorted()
}

private func withAddress(
    of port: UInt16, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
) -> Int32 {
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
}

/// A connection to a port on this Mac, or nil if nobody takes it.
private func connection(to port: UInt16) -> Int32? {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard withAddress(of: port, { connect(descriptor, $0, $1) }) == 0 else {
        close(descriptor)
        return nil
    }
    var on: Int32 = 1
    setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var limit = timeval(tv_sec: 60, tv_usec: 0)
    setsockopt(
        descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    return descriptor
}

/// Whether the other side has ended a connection. Waits for that.
private func isEnded(_ connection: Int32) -> Bool {
    var byte: UInt8 = 0
    let count = recv(connection, &byte, 1, 0)
    return count == 0 || count < 0 && errno == ECONNRESET
}

/// One call as macOS sends it.
private func callMessage(_ procedure: UInt32, _ handle: [UInt8], user: UInt32?) -> [UInt8] {
    var call = NFSWriter()
    call.add(1, 0, 2, 100_003, 3, procedure)
    if let user {
        var sender = NFSWriter()
        sender.add(0, 0, user, 20, 0)
        call.add(1)
        call.add(counted: sender.bytes)
    } else {
        call.add(0, 0)
    }
    call.add(0, 0)
    call.add(counted: handle)
    call.add(long: 0, 0)
    call.add(4096)
    var message = NFSWriter()
    message.add(1 << 31 | UInt32(call.bytes.count))
    message.add(call)
    return message.bytes
}

private func call(
    _ procedure: UInt32, _ handle: [UInt8], user: UInt32?, from client: Int32
) throws {
    let message = callMessage(procedure, handle, user: user)
    #expect(send(client, message, message.count, 0) == message.count)
}

/// Sends one call, and returns the first number of the answer: 0, or the error.
private func answer(
    from client: Int32, to procedure: UInt32, _ handle: [UInt8], user: UInt32?
) throws -> UInt32 {
    try call(procedure, handle, user: user, from: client)
    return try receiveAnswer(from: client)
}

private func receiveAnswer(from client: Int32) throws -> UInt32 {
    func receive(_ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        try #require(recv(client, &buffer, count, MSG_WAITALL) == count)
        return buffer
    }
    var header = NFSReader(try receive(4))
    var reader = NFSReader(try receive(Int(try header.number() & 0x7FFF_FFFF)))
    // The answer to the empty call has nothing after its beginning.
    for _ in 0..<5 { _ = try reader.number() }
    let status = try reader.number()
    return (try? reader.number()) ?? status
}

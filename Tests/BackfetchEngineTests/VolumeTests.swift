import BackfetchCore
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// With the real restic and a real volume, hidden from Finder and in the folder of the test.
@Suite(.ownThreads, .enabled(VolumeSupport.missing) { await VolumeSupport.isThere() })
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
            #expect(try MadeUpBackups.names(in: old.appending(path: time)) == ["Home Folder"])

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
        let folder = try await volume.start()
        let pictures = try MadeUpBackups.newest(in: folder).appending(path: "Home Folder/Pictures")
        for number in 1...count {
            #expect(
                try readFile(pictures.appending(path: "\(number).jpg")) == Data("\(number)".utf8))
        }
        // As Finder does it, without force.
        let result = try Tool.run(
            URL(filePath: "/usr/sbin/diskutil"), ["unmount", folder.path], timeout: 60)
        #expect(result.code == 0, "\(result.output) \(result.errors)")
        try await wait { volume.state == .stopped }
        #expect(try backups.leftovers() == [])
        // And once more.
        try await backups.withVolume(volume) { _, folder in
            let days = try MadeUpBackups.names(in: folder)
            #expect(days.count == 1)
        }
    }

    @Test func nobodyElseCanConnect() async throws {
        let backups = try MadeUpBackups()
        try backups.backUp()
        try await backups.withVolume { volume, _ in
            let port = try #require(volume.port)
            #expect(connection(to: port) == nil)
        }
    }

    /// Whoever is quicker than macOS, or gets hold of the handle, must not see anything.
    @Test func theServerRefusesStrangersAndChanges() throws {
        let backups = try MadeUpBackups()
        let jobs = VolumeJobs(lock: NSCondition())
        let server = try VolumeServer(
            jobs: jobs,
            tree: VolumeTree(
                moments: [], repository: backups.repository, jobs: jobs, listLimit: .seconds(300)),
            contents: VolumeContents(
                folder: backups.scratch.url, repository: backups.repository, jobs: jobs,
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
            let folder = try await volume.start()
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
            try await wait(seconds: 120) {
                try MadeUpBackups.names(in: volume) == ["2026-12-01", "2026-12-29"]
            }
            let old = volume.appending(path: "2026-12-01")
            try await wait(seconds: 120) {
                try MadeUpBackups.names(in: old).allSatisfy { !$0.contains("incomplete") }
            }
            let time = try #require(try MadeUpBackups.names(in: old).first)
            let file = old.appending(path: "\(time)/Home Folder/Documents/a.txt")
            #expect(try readFile(file) == Data("hello".utf8))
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
        let folder = try await volume.start()
        let home = try MadeUpBackups.newest(in: folder).appending(path: "Home Folder")
        async let result = onOwnThread { _ in
            open(home.appending(path: "Documents/a.txt").path, O_RDONLY)
        }
        let hangs = backups.scratch.url.appending(path: "hangs").path
        try await wait { FileManager.default.fileExists(atPath: hangs) }
        // Everything else still works.
        #expect(try MadeUpBackups.names(in: folder).count == 1)
        try await volume.stop()
        #expect(try await result == -1)
        #expect(volume.state == .stopped)
        #expect(try backups.leftovers() == [])
    }

    @Test func withoutBackupsOrDiskThereIsAnAnswer() async throws {
        let backups = try MadeUpBackups()
        try await backups.withVolume { _, folder in
            let days = try MadeUpBackups.names(in: folder)
            #expect(days == [])
        }
        try FileManager.default.removeItem(at: backups.scratch.url.appending(path: "repo"))
        let volume = backups.volume()
        await #expect(throws: RepositoryError.self) { try await volume.start() }
        #expect(volume.state == .stopped)
        #expect(try backups.leftovers() == [])
    }

    private func wait(
        seconds: TimeInterval = 60, until isTrue: () throws -> Bool
    ) async throws {
        let limit = Date.now + seconds
        while try !isTrue() {
            try #require(Date.now < limit, "it did not happen in time")
            try await Task.sleep(for: .milliseconds(100))
        }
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

/// A connection to a port on this Mac, or nil if nobody takes it.
private func connection(to port: UInt16) -> Int32? {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if result == 0 { return descriptor }
    close(descriptor)
    return nil
}

/// Sends one call as macOS does, and returns the first number of the answer: 0, or the error.
private func answer(
    from client: Int32, to procedure: UInt32, _ handle: [UInt8], user: UInt32?
) throws -> UInt32 {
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
    #expect(send(client, message.bytes, message.bytes.count, 0) == message.bytes.count)

    var limit = timeval(tv_sec: 60, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    func receive(_ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        try #require(recv(client, &buffer, count, MSG_WAITALL) == count)
        return buffer
    }
    var header = NFSReader(try receive(4))
    var reader = NFSReader(try receive(Int(try header.number() & 0x7FFF_FFFF)))
    for _ in 0..<6 { _ = try reader.number() }
    return try reader.number()
}

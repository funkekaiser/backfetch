import BackfetchCore
import BackfetchTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct ICloudScanTests {
    private let scratch: Scratch

    init() throws { scratch = try Scratch() }

    @Test func findsOnlyICloudOnlyFiles() throws {
        try scratch.createICloudOnlyFile("a/b/in cloud \u{fc}")
        try scratch.write("local", to: "a/local")
        let scan = try scratch.scan()

        var info = stat()
        #expect(lstat(scratch.path(of: "a/b/in cloud \u{fc}"), &info) == 0)
        let file = try #require(scan.files.first)
        #expect(scan.files.count == 1)
        #expect(file.path == scratch.path(of: "a/b/in cloud \u{fc}"))
        #expect(
            file.state
                == FileState(
                    size: 7,
                    modified: .init(
                        seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec),
                    changed: .init(
                        seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec),
                    isRegularFile: true, isICloudOnly: true, inode: info.st_ino))
        #expect(scan.folders.isEmpty && scan.unreadable.isEmpty)
    }

    @Test func theRealFlagIsTheDefault() throws {
        #expect(FileSystem.real.iCloudOnlyFlag == UInt32(SF_DATALESS))
        try scratch.createICloudOnlyFile("a")
        #expect(
            try ICloudScan(sources: [scratch.url.path], exclusions: [], change: nil).files.isEmpty)
    }

    /// Opening such a folder is what would download its list of contents.
    @Test func neverOpensAnICloudOnlyFolder() throws {
        try scratch.createICloudOnlyFile("cloud/inside")
        try scratch.createICloudOnlyFile("local/inside")
        try scratch.setICloudOnly("cloud", true)
        let opened = Lines()
        var system = FileSystem.standIn
        system.openFolder = {
            opened.add(String(cString: $0))
            return FileSystem.real.openFolder($0)
        }

        let scan = try scratch.scan(system: system)
        #expect(scan.folders == [scratch.path(of: "cloud")])
        #expect(scan.files.map(\.path) == [scratch.path(of: "local/inside")])
        #expect(opened.all == [scratch.url.path, scratch.path(of: "local")])
        #expect(try scratch.scan(["cloud"]).folders == [scratch.path(of: "cloud")])
    }

    @Test func downloadsAreOffWhileLooking() throws {
        let policies = Mutex<[Int32]>([])
        var system = FileSystem.standIn
        system.openFolder = { path in
            let policy = getiopolicy_np(
                IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
            policies.withLock { $0.append(policy) }
            return FileSystem.real.openFolder(path)
        }
        _ = try scratch.scan(system: system)
        #expect(policies.withLock { $0 } == [IOPOL_MATERIALIZE_DATALESS_FILES_OFF])
    }

    @Test func aRefusedDownloadMeansICloudOnly() throws {
        var system = FileSystem.standIn
        system.openFolder = { _ in
            errno = EDEADLK
            return -1
        }
        let scan = try scratch.scan(system: system)
        #expect(scan.folders == [scratch.url.path])
        #expect(scan.unreadable.isEmpty)
    }

    @Test func reportsWhatItCannotRead() throws {
        try scratch.createICloudOnlyFile("locked/a")
        try scratch.createICloudOnlyFile("names only/a")
        try scratch.createICloudOnlyFile("open/a")
        chmod(scratch.path(of: "locked"), 0)
        chmod(scratch.path(of: "names only"), 0o400)
        defer {
            chmod(scratch.path(of: "locked"), 0o755)
            chmod(scratch.path(of: "names only"), 0o755)
        }

        let scan = try scratch.scan()
        #expect(
            Set(scan.unreadable) == [
                MissedItem(path: scratch.path(of: "locked"), reason: "Permission denied"),
                MissedItem(path: scratch.path(of: "names only"), reason: "Permission denied"),
            ])
        #expect(scan.files.map(\.path) == [scratch.path(of: "open/a")])
        #expect(
            try scratch.scan(["missing"]).unreadable.map(\.path) == [scratch.path(of: "missing")])
    }

    /// Reading can also fail in the middle of a folder.
    @Test func reportsAFolderThatStopsAnswering() throws {
        var system = FileSystem.standIn
        system.nextEntry = { _ in
            errno = EIO
            return nil
        }
        #expect(
            try scratch.scan(system: system).unreadable
                == [MissedItem(path: scratch.url.path, reason: "Input/output error")])
        system.nextEntry = { _ in
            errno = EDEADLK
            return nil
        }
        #expect(try scratch.scan(system: system).folders == [scratch.url.path])
    }

    /// A second problem in the same folder must not hide the first.
    @Test func reportsEveryKindOfProblemInAFolder() throws {
        try scratch.createICloudOnlyFile("names only/a")
        let folder = scratch.path(of: "names only")
        chmod(folder, 0o400)
        defer { chmod(folder, 0o755) }
        var system = FileSystem.standIn
        system.nextEntry = { stream in
            if let entry = FileSystem.real.nextEntry(stream) { return entry }
            errno = EDEADLK
            return nil
        }
        let scan = try scratch.scan(["names only"], system: system)
        #expect(scan.folders == [folder])
        #expect(scan.unreadable == [MissedItem(path: folder, reason: "Permission denied")])
    }

    /// For example a disk that is unplugged: everything on it is gone, not deleted.
    @Test func aSourceThatDisappearsMeanwhileIsAGap() throws {
        try scratch.createICloudOnlyFile("disk/folder/a")
        let disk = scratch.path(of: "disk")
        var system = FileSystem.standIn
        system.openFolder = {
            if String(cString: $0).hasSuffix("/folder") {
                try? FileManager.default.removeItem(atPath: disk)
            }
            return FileSystem.real.openFolder($0)
        }
        #expect(try scratch.scan(["disk"], system: system).unreadable.map(\.path) == [disk])
    }

    @Test func aFolderDeletedWhileItIsListedIsNotAGap() throws {
        try scratch.createICloudOnlyFile("gone/a")
        let gone = scratch.path(of: "gone")
        var system = FileSystem.standIn
        system.nextEntry = {
            try? FileManager.default.removeItem(atPath: gone)
            return FileSystem.real.nextEntry($0)
        }
        #expect(try scratch.scan(system: system).unreadable.isEmpty)
    }

    @Test func aFolderDeletedMeanwhileIsNotAGap() throws {
        try scratch.createICloudOnlyFile("gone/a")
        var system = FileSystem.standIn
        system.openFolder = {
            let path = String(cString: $0)
            if path.hasSuffix("/gone") { try? FileManager.default.removeItem(atPath: path) }
            return FileSystem.real.openFolder($0)
        }
        #expect(try scratch.scan(system: system).unreadable.isEmpty)
    }

    @Test func doesNotFollowSymlinks() throws {
        try scratch.createICloudOnlyFile("target/a")
        try scratch.write("", to: "source/local")
        #expect(symlink(scratch.path(of: "target"), scratch.path(of: "source/folder")) == 0)
        #expect(symlink(scratch.path(of: "target/a"), scratch.path(of: "source/file")) == 0)
        for source in ["source", "source/folder", "source/file"] {
            let scan = try scratch.scan([source])
            #expect(scan.files.isEmpty && scan.folders.isEmpty && scan.unreadable.isEmpty)
        }
    }

    /// Otherwise the scan could leave the source, and files outside it could be evicted.
    @Test func doesNotFollowASymlinkThatReplacesAFolder() throws {
        try scratch.createICloudOnlyFile("outside/a")
        try scratch.createICloudOnlyFile("source/folder/b")
        let outside = scratch.path(of: "outside")
        var system = FileSystem.standIn
        system.openFolder = {
            let path = String(cString: $0)
            if path.hasSuffix("/folder") {
                try? FileManager.default.removeItem(atPath: path)
                symlink(outside, path)
            }
            return FileSystem.real.openFolder($0)
        }
        #expect(try scratch.scan(["source"], system: system).files.isEmpty)
    }

    @Test func aSourceCanBeAFileOrEndWithASlash() throws {
        try scratch.createICloudOnlyFile("folder/a")
        for source in ["folder/a", "folder/"] {
            #expect(try scratch.scan([source]).files.map(\.path) == [scratch.path(of: "folder/a")])
        }
    }

    // MARK: - Changes that restic would not notice

    /// Everything that was created since this test began, whatever its time says.
    private let sinceStart = UnnoticedChange(parentStart: .now, parentEnd: nil)

    @Test func aFolderStandsForItsFilesOnlyIfAllOfThemAreMeant() throws {
        for path in ["all/a", "all/sub/b", "all/skipped/c", "mixed/sub/d", "mixed/sub/e", "f"] {
            try scratch.write("local", to: "source/" + path)
        }
        try scratch.createICloudOnlyFile("source/mixed/cloud")
        try scratch.write("local", to: "source/beside/folder/g")
        try scratch.write("inside", to: "source/beside/cloud/h")
        try scratch.setICloudOnly("source/beside/cloud", true)
        let exclusion = try #require(Exclusion(rawValue: scratch.path(of: "source/all/skipped")))
        let scan = try scratch.scan(["source"], exclusions: [exclusion], change: sinceStart)
        #expect(
            Set(scan.unnoticed)
                == Set(
                    ["all", "mixed/sub", "beside/folder", "f"]
                        .map { scratch.path(of: "source/" + $0) }))
        #expect(try scratch.scan(["source"]).unnoticed.isEmpty)
        #expect(
            try scratch.scan(["source/f"], change: sinceStart).unnoticed
                == [scratch.path(of: "source/f")])
    }

    /// The flag is not the only sign: macOS can also refuse to list a folder.
    @Test func aFolderThatCannotBeListedIsNotPartOfAnotherOne() throws {
        try scratch.write("local", to: "source/folder/a")
        try scratch.write("inside", to: "source/folder/cloud/b")
        var system = FileSystem.standIn
        system.openFolder = {
            if String(cString: $0).hasSuffix("/cloud") {
                errno = EDEADLK
                return -1
            }
            return FileSystem.real.openFolder($0)
        }
        #expect(
            try scratch.scan(["source"], change: sinceStart, system: system).unnoticed
                == [scratch.path(of: "source/folder/a")])
    }

    /// restic may be able to open it a moment later.
    @Test func aFolderThatCannotBeOpenedMayHaveChanged() throws {
        try scratch.write("local", to: "source/locked/a")
        let folder = scratch.path(of: "source/locked")
        #expect(chmod(folder, 0) == 0)
        defer { chmod(folder, 0o755) }
        #expect(try scratch.scan(["source"], change: sinceStart).unnoticed == [folder])
        #expect(try scratch.scan(["source"]).unnoticed.isEmpty)
    }

    /// The same for one that can be read only in part, and for a source that is not there yet.
    @Test func whatCannotBeReadInFullMayHaveChanged() throws {
        try scratch.write("local", to: "source/names only/a")
        try scratch.write("local", to: "source/names only/sub/b")
        let folder = scratch.path(of: "source/names only")
        #expect(chmod(folder, 0o400) == 0)
        defer { chmod(folder, 0o755) }
        #expect(try scratch.scan(["source"], change: sinceStart).unnoticed == [folder])

        #expect(chmod(folder, 0o755) == 0)
        var system = FileSystem.standIn
        system.nextEntry = { _ in
            errno = EIO
            return nil
        }
        let source = scratch.path(of: "source")
        #expect(
            try scratch.scan(["source"], change: sinceStart, system: system).unnoticed == [source])
        let missing = scratch.path(of: "missing/disk")
        #expect(try scratch.scan(["missing/disk"], change: sinceStart).unnoticed == [missing])
    }

    /// One file that restic can compare is enough to keep its folder, or it would be read as well.
    @Test func aFileThatHasNotChangedKeepsItsFolder() throws {
        try scratch.write("old", to: "source/folder/sub/old")
        let old = scratch.path(of: "source/folder/sub/old")
        var info = stat()
        #expect(lstat(old, &info) == 0)
        while Date.now.timeIntervalSince1970 < Double(info.st_ctimespec.tv_sec + 1) {
            usleep(10_000)
        }
        let change = UnnoticedChange(parentStart: .now, parentEnd: nil)
        try scratch.write("new", to: "source/folder/sub/new")
        try scratch.write("new", to: "source/folder/other/new")
        #expect(
            Set(try scratch.scan(["source"], change: change).unnoticed)
                == [
                    scratch.path(of: "source/folder/sub/new"),
                    scratch.path(of: "source/folder/other"),
                ])
    }
}

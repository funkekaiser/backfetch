import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct VolumesTests {
    private let scratch: Scratch

    init() throws { scratch = try Scratch() }

    private func path(of location: Volumes.Location) throws -> String {
        guard case .here(let path) = location else {
            throw DestinationTestFailure("the disk was not found")
        }
        return path
    }

    @Test func findsTheDiskWhereverItIsMounted() throws {
        let disk = try TestDisk(in: scratch.url)
        let first = scratch.url.appending(path: "first")
        try disk.attach(at: first)
        let picked = first.appending(path: "it's my backup")
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)

        let folder = try Volumes.destination(for: picked)
        #expect(folder.path == "it's my backup")
        try scratch.expectWholeBackups(
            to: .folder(folder), folder: scratch.url.appending(path: "app"))
        #expect(FileManager.default.fileExists(atPath: picked.appending(path: "config").path))

        // The mount point stays behind as an ordinary folder on the startup disk.
        try disk.detach()
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        #expect(try Volumes.locate(folder) == .notConnected)

        let second = scratch.url.appending(path: "other place")
        try disk.attach(at: second)
        #expect(try self.path(of: Volumes.locate(folder)).hasSuffix("other place/it's my backup"))
        withExtendedLifetime(disk) {}
    }

    @Test func doesNotGuessBetweenTwoDisksWithTheSameID() throws {
        let disk = try TestDisk(in: scratch.url)
        let copy = try TestDisk(in: scratch.url, copyOf: disk)
        try disk.attach(at: scratch.url.appending(path: "a"))
        try copy.attach(at: scratch.url.appending(path: "b"))
        let folder = try Volumes.destination(for: scratch.url.appending(path: "a"))
        #expect(folder.path.isEmpty)
        #expect(throws: VolumeProblem.self) { try Volumes.locate(folder) }
        try copy.detach()
        #expect(try path(of: Volumes.locate(folder)).hasSuffix("/a"))
        withExtendedLifetime((disk, copy)) {}
    }

    /// Once a disk is gone, the folder below its mount point answers with the ID of the startup disk.
    @Test func aDiskThatIsBeingEjectedIsNotTakenForTheStartupDisk() throws {
        let disk = try MemoryDisk(at: scratch.url.appending(path: "disk"))
        let startup = try Volumes.destination(for: scratch.url)
        let isDone = Mutex(false)
        let looking = DispatchGroup()
        looking.enter()
        Thread.detachNewThread {
            while !isDone.withLock({ $0 }) {
                #expect(throws: Never.self) { try Volumes.locate(startup) }
            }
            looking.leave()
        }
        for _ in 0..<40 {
            try? disk.unmount()
            try? disk.mount()
        }
        isDone.withLock { $0 = true }
        looking.wait()
        withExtendedLifetime(disk) {}
    }

    @Test func refusesALinkThatLeavesTheDisk() throws {
        let disk = try TestDisk(in: scratch.url)
        let mountPoint = scratch.url.appending(path: "disk")
        try disk.attach(at: mountPoint)
        try FileManager.default.createSymbolicLink(
            at: mountPoint.appending(path: "link"), withDestinationURL: scratch.url)
        let volume = try Volumes.destination(for: mountPoint).volume
        // Leads nowhere now, but would lead to another disk once that one is connected.
        try FileManager.default.createSymbolicLink(
            at: mountPoint.appending(path: "broken"),
            withDestinationURL: scratch.url.appending(path: "away"))
        for path in ["link", "link/not there yet", "broken", "broken/not there yet"] {
            let folder = try Destination.Folder(volume: volume, path: path)
            #expect(throws: VolumeProblem.self) { try Volumes.locate(folder) }
        }
        let missing = try Destination.Folder(volume: volume, path: "not/there yet")
        #expect(try path(of: Volumes.locate(missing)).hasSuffix("/disk/not/there yet"))
        withExtendedLifetime(disk) {}
    }

    @Test func findsAFolderOnTheStartupDisk() throws {
        let folder = try Volumes.destination(for: scratch.url)
        let found = try path(of: Volumes.locate(folder))
        try scratch.write("x", to: "marker")
        #expect(FileManager.default.fileExists(atPath: found + "/marker"))
    }

    @Test func refusesAVolumeWithoutAnID() {
        #expect(throws: VolumeProblem.self) {
            try Volumes.destination(for: URL(filePath: "/dev"))
        }
    }

    /// The top of the startup disk is a sealed snapshot. It could be picked, but never found again.
    @Test func refusesADiskThatCanOnlyBeRead() {
        #expect(throws: VolumeProblem.self) {
            try Volumes.destination(for: URL(filePath: "/"))
        }
    }

    /// The folders around the home folder are on another volume of the same disk, and the disk image is a file
    /// on it.
    @Test func refusesTheDiskOfTheHomeFolder() throws {
        let scratch = try Scratch(isOnStartupDisk: true)
        let home = scratch.url.appending(path: "home")
        let image = scratch.url.appending(path: "image")
        let disk = try TestDisk(in: scratch.url, fileSystem: "APFS")
        try disk.attach(at: image)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        for folder in [home, scratch.url, URL(filePath: "/"), image] {
            #expect(throws: VolumeProblem.self) {
                try Volumes.refuseDisk(ofHome: home, for: folder)
            }
        }
        withExtendedLifetime(disk) {}
    }

    /// With a disk in memory, which is another one for macOS.
    @Test func refusesAnotherPartitionOfTheDiskButNoOtherDisk() throws {
        func run(_ program: String, _ arguments: String...) throws -> String {
            let result = try runForDestinationTest(program, arguments, in: scratch.url)
            guard result.code == 0 else { throw DestinationTestFailure(result.output) }
            return result.output
        }
        let output = try patiently {
            try run("/usr/bin/hdiutil", "attach", "-nomount", "ram://131072")
        }
        let disk = String(try #require(output.firstMatch(of: /\/dev\/disk\d+/)).output)
        defer {
            #expect(throws: Never.self) {
                try patiently { try run("/usr/bin/hdiutil", "detach", "-force", disk) }
            }
        }
        _ = try run(
            "/usr/sbin/diskutil", "partitionDisk", disk, "GPT", "%noformat%", "%noformat%", "30M",
            "%noformat%", "%noformat%", "R")
        let partitions = try (1...2).map { number in
            let folder = scratch.url.appending(path: "partition \(number)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            // Each partition has an APFS container of its own, which looks like a disk.
            let created = try run(
                "/usr/sbin/diskutil", "apfs", "createContainer", "\(disk)s\(number)")
            let container = String(try #require(created.firstMatch(of: /operation: (disk\d+)/)).1)
            _ = try run(
                "/usr/sbin/diskutil", "apfs", "addVolume", container, "APFS", "Test", "-nomount")
            _ = try run(
                "/sbin/mount", "-t", "apfs", "-o", "nobrowse", "/dev/\(container)s1", folder.path)
            return folder
        }
        #expect(throws: VolumeProblem.self) {
            try Volumes.refuseDisk(ofHome: partitions[0], for: partitions[1])
        }
        try Volumes.refuseDisk(ofHome: scratch.url, for: partitions[0])
        // The same between two destinations.
        let other = try Volumes.destination(for: partitions[0])
        for folder in partitions {
            #expect(throws: VolumeProblem.self) {
                try Volumes.refuseDisk(ofOther: other, for: folder)
            }
        }
        try Volumes.refuseDisk(ofOther: other, for: scratch.url)
        // A disk that is not connected cannot be the one that was picked.
        try Volumes.refuseDisk(
            ofOther: .init(volume: UUID(), path: ""), for: partitions[0])
        #expect(Volumes.name(of: partitions[0]) == "Test")
    }

    /// HFS+ knows only whole seconds, and this file seems to be older than the start.
    @Test func countsWhatWasWrittenAlthoughTheDiskRoundsItsDates() throws {
        try scratch.write("12345", to: "data/new")
        let start = Date.now
        try FileManager.default.setAttributes(
            [.modificationDate: start - 0.9], ofItemAtPath: scratch.path(of: "data/new"))
        #expect(Volumes.bytesWritten(to: scratch.path(of: "data"), since: start) == 5)
        #expect(Volumes.bytesWritten(to: scratch.path(of: "data"), since: start + 60) == 0)
    }

    @Test func anUnknownDiskIsNotConnected() throws {
        #expect(try Volumes.locate(.init(volume: UUID(), path: "")) == .notConnected)
    }
}

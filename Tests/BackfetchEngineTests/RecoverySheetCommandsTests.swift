import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct RecoverySheetCommandsTests {
    private let scratch: Scratch

    init() throws { scratch = try Scratch() }

    /// Does what a person with nothing but the sheet would do: paste the commands into a shell.
    @Test func theCommandsOnTheSheetRestoreTheNewestCompleteBackup() throws {
        let key = RecoveryKey.random()
        var restic = scratch.restic(password: key.text)
        let folder = scratch.url.appending(path: "it's a $HOME disk").path
        restic.repository = Destination.Folder.repository(at: folder)
        let source = scratch.url.appending(path: "source").path
        func run(_ arguments: String...) throws {
            #expect(try restic.run(arguments, onLine: { _ in }).code == 0)
        }
        try run("init")
        try scratch.write("complete", to: "source/file.txt")
        try run(
            "backup", "--tag", "\(Retention.tag),\(Retention.complete)", source)
        try scratch.write("newer, but incomplete", to: "source/file.txt")
        try run("backup", "--tag", Retention.tag, source)

        let sheet = RecoverySheet(folder: folder, key: key).text
        let commands = sheet.split(separator: "\n").filter { $0.hasPrefix("    ") }
        #expect(commands.count == 4)
        let home = scratch.url.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        func followTheSheet() throws -> Int32 {
            let shell = Process()
            shell.executableURL = URL(filePath: "/bin/sh")
            shell.arguments = ["-ec", commands.joined(separator: "\n")]
            shell.environment = [
                "PATH": restic.executable.deletingLastPathComponent().path + ":/usr/bin:/bin",
                "HOME": home.path, "RESTIC_PASSWORD": key.text,
            ]
            shell.standardOutput = FileHandle.nullDevice
            shell.standardError = FileHandle.nullDevice
            try shell.run()
            shell.waitUntilExit()
            return shell.terminationStatus
        }

        #expect(try followTheSheet() == 0)
        let restored = home.path + "/Restored by restic" + source + "/file.txt"
        #expect(try String(contentsOfFile: restored, encoding: .utf8) == "complete")

        // A second try must not overwrite what the person has done with the files since, nor mix
        // two backups in one folder.
        try Data("edited".utf8).write(to: URL(filePath: restored))
        #expect(try followTheSheet() != 0)
        #expect(try String(contentsOfFile: restored, encoding: .utf8) == "edited")
    }
}

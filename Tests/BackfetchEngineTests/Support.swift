import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

extension Scratch {
    /// An empty program in an app of its own. Returns the program.
    func fakeApp(in folder: String = "Applications") throws -> URL {
        let program = "\(folder)/Backfetch.app/Contents/MacOS/Backfetch"
        try write("", to: program)
        let file = url.appending(path: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// A runner for the pinned restic and a repository in this folder.
    func restic(password: String = "test-password") -> ResticRunner {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return runner(root.appending(path: "vendor/restic/restic"), password: password)
    }

    static func quickRecoveryKey() throws -> RecoveryKey {
        try RecoveryKey(typed: String(repeating: "test", count: 10))
    }

    /// A runner for a shell script that stands in for restic.
    func fakeRestic(_ script: String) throws -> ResticRunner {
        runner(try writeScript(script, to: "fake-restic"), password: "test-password")
    }

    /// The real restic behind a shell script that can step in. `$command` is restic's command, and
    /// "calls" in this folder lists all of them.
    func wrappedRestic(_ script: String) throws -> URL {
        try fakeRestic(
            """
            for argument in "$@"; do case "$argument" in
              backup|cat|check|forget|list|ls|prune|restore|rewrite|snapshots|stats|tag|unlock) command=$argument; break ;;
            esac; done
            echo "$command" >> '\(url.path)/calls'
            \(script)
            exec '\(restic().executable.path)' "$@"
            """
        ).executable
    }

    /// How often the script of ``wrappedRestic(_:)`` was called with this command.
    func calls(of command: String) throws -> Int {
        try String(contentsOf: url.appending(path: "calls"), encoding: .utf8)
            .split(separator: "\n").count { $0 == command }
    }

    /// The files in the repository that contain the saved data, with their sizes.
    func dataFiles() throws -> [String: Int] {
        let folder = url.appending(path: "repo/data")
        var files: [String: Int] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        where path.count > 64 {
            let file = folder.appending(path: path)
            let size: Int = try #require(
                try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            files[path] = size
        }
        return files
    }

    /// Starts a restic command that takes many minutes, and returns once it has locked the repository. The
    /// repository has to contain some data. End it with a signal.
    func startSlowRestic(
        _ arguments: [String], password: String = "test-password"
    ) throws -> ChildProcess {
        let restic = restic(password: password)
        let process = try ChildProcess(
            executable: restic.executable.path,
            arguments: ["--repo", restic.repository, "--no-cache", "--limit-download", "1"]
                + arguments,
            environment: ["RESTIC_PASSWORD": restic.password, "HOME": url.path],
            workingDirectory: nil)
        let locks = url.appending(path: "repo/locks").path
        // While restic writes the file, it has a longer, temporary name.
        while try !FileManager.default.contentsOfDirectory(atPath: locks)
            .contains(where: { $0.count == 64 })
        {
            try #require(!process.waitForExit(seconds: 0.05), "restic ended too early")
        }
        return process
    }

    /// For a script: what `restic check` writes when it finds damage.
    static let reportDamage = #"""
        printf '%s\n' '{"message_type":"error","message":"pack bfdec03a: does not exist\n"}'
        printf '%s\n' '{"message_type":"exit_error","code":1,"message":"Fatal: repository contains errors"}'
        exit 1
        """#

    private func runner(_ executable: URL, password: String) -> ResticRunner {
        ResticRunner(
            executable: executable, repository: url.appending(path: "repo").path,
            password: password, cacheDirectory: url.appending(path: "cache"))
    }
}

/// Collects lines from the runner.
final class Lines: Sendable {
    private let storage = Mutex<[String]>([])
    var all: [String] { storage.withLock { $0 } }
    func add(_ line: String) { storage.withLock { $0.append(line) } }
}

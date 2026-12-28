import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

/// Does what `docs/repairing.md` says, with its own commands.
extension BackupJobTests {
    /// The commands of one step, as they are in the guide.
    private func commands(ofStep step: Int) throws -> String {
        let guide = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/repairing.md")
        let text = try String(contentsOf: guide, encoding: .utf8)
        let section = try #require(
            text.components(separatedBy: "\n## ").first { $0.hasPrefix("\(step). ") })
        return section.components(separatedBy: "```").enumerated()
            .filter { $0.offset % 2 == 1 }.map { $0.element.trimmingPrefix("sh\n") }.joined()
    }

    /// Runs commands in the shell of Terminal. The password is typed where the guide asks for it.
    private func shell(_ commands: String) throws -> (code: Int32, output: String) {
        let restic = scratch.restic()
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: "home/Desktop"), withIntermediateDirectories: true)
        try scratch.write("test-password\n", to: "typed")
        let result = try Tool.run(
            URL(filePath: "/bin/zsh"),
            ["-fc", "exec 2>&1 <'\(scratch.path(of: "typed"))'\n\(commands)"],
            environment: [
                "PATH": restic.executable.deletingLastPathComponent().path + ":/usr/bin:/bin",
                "HOME": scratch.path(of: "home"), "RESTIC_REPOSITORY": restic.repository,
            ], timeout: 120)
        return (result.code, result.output)
    }

    /// After step 3, the password is known.
    private func repair(step: Int) throws -> (code: Int32, output: String) {
        try shell("export RESTIC_PASSWORD=test-password\n" + commands(ofStep: step))
    }

    private func setTurnedOff(_ isOff: Bool) throws {
        var settings = try configuration()
        settings.isTurnedOff = isOff ? true : nil
        try save(settings)
    }

    /// Three backups. Only the two older ones have the file "deleted", and "changed" was different in them.
    /// Then the stored file with the contents of the first is removed, and Backfetch notices it.
    private func damagedBackups() throws -> (repository: Repository, old: [Date]) {
        let repository = try setUp()
        for name in ["same", "deleted", "changed"] {
            try scratch.writeRandomFile("source/\(name)", megabytes: 1)
        }
        for days in [30.0, 20] {
            var job = job
            job.now = { .now - days * 24 * 3600 }
            #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        }
        let largest = try #require(try scratch.dataFiles().max { $0.value < $1.value }).key
        try FileManager.default.removeItem(at: scratch.url.appending(path: "repo/data/\(largest)"))
        try FileManager.default.removeItem(at: scratch.url.appending(path: "source/deleted"))
        try scratch.writeRandomFile("source/changed", megabytes: 1)
        try makeTidyUpDue()
        #expect(try job.run().damage != nil)
        return (repository, try repository.snapshots().map(\.time).sorted())
    }

    @Test func theRepairGuideSavesWhatCanBeSaved() async throws {
        let (repository, old) = try damagedBackups()

        try setTurnedOff(true)
        #expect(throws: TurnedOff.self) { try job.run() }
        let look = try shell(commands(ofStep: 3))
        #expect(look.code == 1 && look.output.contains("does not exist"), "\(look.output)")
        #expect(try repair(step: 4).code == 0)
        #expect(try repository.snapshots().allSatisfy { $0.tags == ["backfetch"] })

        // Backfetch stores again what is still there.
        try setTurnedOff(false)
        _ = try job.run()
        try setTurnedOff(true)
        let second = try repair(step: 5)
        #expect(second.code == 1, "\(second.output)")

        let cut = try repair(step: 6)
        #expect(cut.code == 0 && cut.output.contains("no errors were found"), "\(cut.output)")
        let list = try String(
            contentsOfFile: scratch.path(of: "home/Desktop/Repaired backups.txt"), encoding: .utf8)
        for name in ["deleted", "changed"] {
            #expect(list.contains("source/\(name)\": removed missing content"))
        }
        #expect(!list.contains("source/same\""))
        #expect(!list.contains("source/one.txt\""))

        // Turned on again, the next check is clean, and nothing from before is ever removed.
        try setTurnedOff(false)
        try makeTidyUpDue()
        let status = try job.run()
        #expect(status.damage == nil && status.lastAttempt?.outcome == .complete(vanished: []))
        let snapshots = try repository.snapshots()
        #expect(Set(snapshots.map(\.time)).isSuperset(of: old))
        #expect(snapshots.filter { old.contains($0.time) }.allSatisfy { $0.tags == ["backfetch"] })
        #expect(Retention.removable(snapshots).isEmpty)

        // What was still on the Mac is whole again, in the newest backup and in the oldest.
        let sorted = snapshots.sorted { $0.time < $1.time }
        func restored(_ snapshot: Snapshot?, _ folder: String) throws -> String {
            let target = scratch.path(of: folder)
            let id = try #require(snapshot).id
            #expect(
                try repository.output(["restore", id, "--target", target]).exit.code == 0)
            return target + source
        }
        let files = FileManager.default
        let newest = try restored(sorted.last, "newest")
        #expect(files.contentsEqual(atPath: newest, andPath: source))
        let oldest = try restored(sorted.first, "oldest")
        #expect(files.contentsEqual(atPath: oldest + "/same", andPath: source + "/same"))
        // The rest is short, without any warning. The guide says so.
        let size = try files.attributesOfItem(atPath: oldest + "/deleted")[.size] as? Int
        #expect(try #require(size) < 1_000_000)

        // The last commands of the guide, with an ID from the list.
        let id = try #require(sorted.first).id
        let last = try shell(
            "export RESTIC_PASSWORD=test-password\n"
                + commands(ofStep: 7).replacing(" ID", with: " \(id)"))
        #expect(last.code == 0, "\(last.output)")
        #expect(try repository.snapshots().count == snapshots.count - 1)
    }

    /// `tag` and most other commands fail until its entry is gone. The guide says to enter the line of `check`.
    @Test func theRepairGuideWorksWithAnUnreadableSnapshot() throws {
        let repository = try setUp()
        _ = try job.run()
        _ = try job.run()
        let name = try #require(try repository.snapshots().min { $0.time < $1.time }).id
        let file = scratch.path(of: "repo/snapshots/\(name)")
        #expect(chmod(file, 0o600) == 0)
        try Data("damaged".utf8).write(to: URL(filePath: file))

        let look = try shell(commands(ofStep: 3))
        #expect(look.code == 1)
        let line = try #require(
            look.output.split(separator: "\n").first {
                $0.hasPrefix("restic repair snapshots --forget \(name)")
            }, "\(look.output)")
        #expect(try repair(step: 4).output.contains("failed to load snapshot"))
        #expect(try shell("export RESTIC_PASSWORD=test-password\n\(line)").code == 0)
        #expect(try repair(step: 4).code == 0)
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try repair(step: 5).code == 0)
        #expect(try repository.snapshots().count == 2)
    }
}

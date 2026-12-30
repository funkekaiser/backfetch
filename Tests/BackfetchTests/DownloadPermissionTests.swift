import BackfetchTestSupport
import Darwin
import Foundation
import Testing

@testable import Backfetch

/// macOS does not let a background job download iCloud-only files unless the job asks for it. Tested with the real
/// program, because the permission belongs to a process and is inherited by those that it starts. In the system call,
/// 1 asks for it and 2 sets it.
struct DownloadPermissionTests {
    /// The job is started without the permission, as by launchd. Started from Terminal, it could have it already, and
    /// nobody would notice that it does not ask.
    @Test func theJobLetsResticDownloadFilesThatAreOnlyInICloud() throws {
        let program = try RealProgram()
        let policies = program.folder.appending(path: "policies")
        try program.writeScript(
            """
            for argument in "$@"; do case "$argument" in
              cat|backup)
                /usr/bin/perl -e '
                  $policy = pack("iii", \(IOPOL_SCOPE_PROCESS), \(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES), 0);
                  syscall(\(SYS_iopolicysys), 1, $policy) == 0 or die;
                  print "$ARGV[0] ", (unpack("iii", $policy))[2], "\\n"' "$argument" >> '\(policies.path)'
                break ;;
            esac; done
            exec '\(RealProgram.restic.path)' "$@"
            """, to: "restic")

        let job = Process()
        job.executableURL = URL(filePath: "/usr/bin/perl")
        job.arguments = [
            "-e",
            """
            $policy = pack("iii", \(IOPOL_SCOPE_PROCESS), \(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES), \
            \(IOPOL_MATERIALIZE_DATALESS_FILES_OFF));
            syscall(\(SYS_iopolicysys), 2, $policy) == 0 or die;
            exec @ARGV or die;
            """,
            program.folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch").path,
            "run", try program.id().uuidString,
        ]
        job.environment = [
            "HOME": program.folder.path, "BACKFETCH_TEST_FOLDER": program.folder.path,
        ]
        job.standardInput = FileHandle.nullDevice
        try job.run()
        job.waitUntilExit()
        #expect(job.terminationStatus == 0)
        #expect(try program.status()?.lastAttempt?.outcome == .complete(vanished: []))

        let lines = try String(contentsOf: policies, encoding: .utf8).split(separator: "\n")
        // The first shows that it really began without the permission.
        #expect(lines.first == "cat \(IOPOL_MATERIALIZE_DATALESS_FILES_OFF)")
        #expect(
            lines.filter { $0.hasPrefix("backup") }
                == ["backup \(IOPOL_MATERIALIZE_DATALESS_FILES_ON)"])
    }
}

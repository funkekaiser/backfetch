import BackfetchTestSupport
import Darwin
import Foundation
import Testing

@testable import BackfetchEngine

extension BackupJobTests {
    /// The job ends its process when it is done, and the next backup may start. Local copies that are not removed by
    /// then would stay on this Mac.
    @Test func theBackupGoesOnOnlyWhenTheLastLocalCopyIsRemoved() throws {
        try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        let ended = scratch.path(of: "restic has ended")
        let evicted = scratch.path(of: "evicted")
        let early = scratch.path(of: "too early")
        var job = job
        // Looks at whatever restic is asked to do after the backup.
        job.restic = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              '\(scratch.restic().executable.path)' "$@"
              code=$?
              touch '\(ended)'
              exit $code
            fi
            if [ -e '\(ended)' ] && [ ! -e '\(evicted)' ]; then touch '\(early)'; fi
            """)
        job.iCloud = .standIn
        // Nothing has this flag, so the file looks as if it had just been downloaded.
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = { _ in
            // Still busy when restic has long ended. On a slow Mac, a mistake could go unnoticed, but nothing fails
            // that is right.
            for _ in 0..<300 where access(ended, F_OK) != 0 { usleep(100_000) }
            usleep(1_000_000)
            _ = FileManager.default.createFile(atPath: evicted, contents: nil)
        }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(access(ended, F_OK) == 0 && access(evicted, F_OK) == 0)
        #expect(access(early, F_OK) != 0)
    }
}

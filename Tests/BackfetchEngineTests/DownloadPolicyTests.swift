import Darwin
import Testing

@testable import BackfetchEngine

struct DownloadPolicyTests {
    private var threadPolicy: Int32 {
        getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    }

    @Test func isOffOnlyInsideTheBlock() throws {
        struct Stop: Error {}
        let before = threadPolicy
        try DownloadPolicy.withoutDownloads {
            #expect(threadPolicy == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        }
        #expect(threadPolicy == before)
        #expect(throws: Stop.self) { try DownloadPolicy.withoutDownloads { throw Stop() } }
        #expect(threadPolicy == before)
    }

    @Test func canBeAllowedForTheProcess() throws {
        try DownloadPolicy.allowDownloads()
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
        #expect(policy == IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    }
}

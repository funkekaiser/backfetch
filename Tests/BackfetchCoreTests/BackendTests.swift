import Foundation
import Testing

@testable import BackfetchCore

struct BackendTests {
    @Test func s3KeysDoNotPrintThemselves() throws {
        let keys = S3Keys(id: "public-part", secret: "secret-part")
        let destination = NewDestination.s3(
            try .init(endpoint: "https://example.com", bucket: "b", prefix: nil, region: "r"), keys)
        for text in ["\(keys)", String(reflecting: keys), "\(destination)", "\([keys])"] {
            #expect(!text.contains("part"))
        }
    }
}

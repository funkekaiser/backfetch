import Foundation
import Testing

@testable import BackfetchCore

struct ConfigurationTests {
    private func configuration(
        sources: [String], exclusions: [String] = []
    ) throws -> Configuration {
        Configuration(
            destination: .folder(try .init(volume: UUID(), path: "backup")), repositoryID: "id",
            host: "mac", sources: sources, exclusions: exclusions.compactMap(Exclusion.init))
    }

    @Test func acceptsSeparateSources() throws {
        try configuration(sources: ["/a/b", "/a/bc"], exclusions: ["/a/b/c"]).validate()
    }

    @Test(
        arguments: [
            ([], []), (["relative"], []), (["/a/../b"], []),
            // Each source would be empty in a backup that restic calls a success.
            (["/a/build/project"], ["/a/build"]), (["/a/b"], ["/a"]), (["/a/b"], ["/*/b"]),
            (["/a", "/a/b"], []), (["/a", "/a"], []), (["/", "/a"], []),
        ] as [([String], [String])])
    func refusesWhatWouldBackUpLessThanExpected(sources: [String], exclusions: [String]) throws {
        let configuration = try configuration(sources: sources, exclusions: exclusions)
        #expect(throws: InvalidConfiguration.self) { try configuration.validate() }
    }

    @Test func cleansPaths() throws {
        let configuration = try configuration(sources: ["/a//b/", "/"])
        #expect(configuration.sources == ["/a/b", "/"])
    }

    /// Reading a file does not clean the paths. With these, every source would seem to be missing.
    @Test(arguments: ["/a//b", "/a/b/", "/a/./b", "/a/../b"])
    func refusesPathsInAFileThatAreNotClean(path: String) throws {
        func read(_ path: String) throws -> Configuration {
            var saved = try configuration(sources: ["/a/b"])
            saved.sources = [path]
            let data = try JSONEncoder().encode(saved)
            return try JSONDecoder().decode(Configuration.self, from: data)
        }
        try read("/a/b").validate()
        let unclean = try read(path)
        #expect(unclean.sources == [path])
        #expect(throws: InvalidConfiguration("“\(path)” is not a plain full path.")) {
            try unclean.validate()
        }
    }

    @Test func overTheSizeLimitTwoPercentMoreThanNeededIsFreed() throws {
        var configuration = try configuration(sources: ["/a"])
        #expect(configuration.excess(of: .max) == 0)
        configuration.sizeLimit = 1000
        #expect(configuration.excess(of: 1000) == 0 && configuration.excess(of: 1001) == 21)
        #expect(Configuration.suggestedSizeLimit(filesSize: 500) == 1000)
    }

    @Test func survivesBeingSaved() throws {
        var original = try configuration(sources: ["/a"], exclusions: ["/a/*/b"])
        original.sizeLimit = 5
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(Configuration.self, from: data) == original)
    }
}

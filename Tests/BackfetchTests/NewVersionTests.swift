import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import Backfetch

/// The line in the menu about a newer version. GitHub is never asked here.
@MainActor @Suite(.serialized)
struct NewVersionTests {
    /// Settings of the app that are only in memory.
    private final class Memory: UserDefaults {
        private var values: [String: Any] = [:]
        override func object(forKey name: String) -> Any? { values[name] }
        override func set(_ value: Any?, forKey name: String) { values[name] = value }
    }

    /// Stands in for GitHub and the clock.
    private final class World {
        let memory = Memory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var answer: String? = #"{"tag_name": "v1.10.0"}"#
        var questions = 0

        @MainActor func start(_ current: String?) -> NewVersion {
            NewVersion(
                current: current, memory: memory, clock: { self.now },
                ask: {
                    self.questions += 1
                    return self.answer.map { Data($0.utf8) }
                })
        }
    }

    private let world = World()

    @Test(arguments: [
        ("v1.10.0", "1.9.9"), ("v2.0.0", "1.99.99"), ("v1.9.10", "1.9.9"), ("v0.1.0", "0.0.9"),
    ])
    func aHigherVersionIsShown(tag: String, current: String) async {
        world.answer = #"{"tag_name": "\#(tag)", "html_url": "https://example.com"}"#
        let new = world.start(current)
        #expect(new.available == nil)
        await new.look()
        #expect(new.available.map { "v\($0)" } == tag)
        // Whatever address the answer has.
        #expect(
            new.page?.absoluteString
                == "https://github.com/funkekaiser/backfetch/releases/tag/\(tag)")
    }

    @Test(arguments: [
        nil, "", "<html>", "[]", "{}", #"{"message": "Not Found"}"#, #"{"tag_name": 2}"#,
        #"{"tag_name": "v1.9.9"}"#, #"{"tag_name": "v1.9.8"}"#, #"{"tag_name": "v0.10.0"}"#,
        #"{"tag_name": "2.0.0"}"#, #"{"tag_name": "v2.0"}"#, #"{"tag_name": "v2.0.0.0"}"#,
        #"{"tag_name": "v2.0.0-beta.1"}"#, #"{"tag_name": "v2.0.0/../../x"}"#,
        #"{"tag_name": "v2.0.0\n"}"#, #"{"tag_name": "v-2.0.0"}"#, #"{"tag_name": "v٢.0.0"}"#,
        #"{"tag_name": "v99999999999999999999.0.0"}"#,
    ])
    func anythingElseIsSilence(answer: String?) async {
        world.answer = answer
        let new = world.start("1.9.9")
        await new.look()
        #expect(new.available == nil && new.page == nil && world.questions == 1)
    }

    @Test(arguments: [nil, "rubbish", #"{"tag_name": "v1.10.0"}"#])
    func gitHubIsAskedAtMostOnceADay(answer: String?) async {
        world.answer = answer
        await world.start("1.0.0").look()
        world.now += 24 * 60 * 60 - 1
        // Also after the app was opened again.
        let new = world.start("1.0.0")
        await new.look()
        #expect(world.questions == 1)
        world.now += 1
        await new.look()
        await new.look()
        #expect(world.questions == 2)
    }

    @Test func aWrongClockDoesNotEndTheQuestions() async {
        world.now += 1000 * 24 * 60 * 60
        await world.start("1.0.0").look()
        world.now -= 1000 * 24 * 60 * 60
        await world.start("1.0.0").look()
        #expect(world.questions == 2)
    }

    @Test func theLineStaysUntilTheUpdate() async {
        await world.start("1.0.0").look()
        #expect(world.start("1.0.0").available == "1.10.0")
        #expect(world.start("1.10.0").available == nil)
        // A day without a connection.
        world.now += 24 * 60 * 60
        world.answer = nil
        let new = world.start("1.0.0")
        await new.look()
        #expect(world.questions == 2 && new.available == "1.10.0")
        // The release was withdrawn.
        world.now += 24 * 60 * 60
        world.answer = #"{"tag_name": "v1.0.0"}"#
        await new.look()
        #expect(new.available == nil)
    }

    @Test func developmentBuildsDoNotAsk() async {
        let new = world.start(AppVersion.number(in: ["CFBundleShortVersionString": "0.0.0"]))
        await new.look()
        await world.start(AppVersion.number(in: [:])).look()
        #expect(world.questions == 0 && new.available == nil)
        #expect(AppVersion.number(in: ["CFBundleShortVersionString": "1.2.3"]) == "1.2.3")
    }

    // MARK: The question

    /// Answers in place of GitHub.
    private final class FakeGitHub: URLProtocol {
        static let answer = Mutex((status: 200, body: Data()))
        static let request = Mutex<URLRequest?>(nil)

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let request = request
            Self.request.withLock { $0 = request }
            let answer = Self.answer.withLock { $0 }
            guard let url = request.url,
                let response = HTTPURLResponse(
                    url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: answer.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func ask(status: Int = 200, _ body: Data) async -> Data? {
        FakeGitHub.answer.withLock { $0 = (status, body) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGitHub.self]
        return await NewVersion.askGitHub(configuration)
    }

    @Test func theQuestionSaysNothingAboutTheUser() async throws {
        #expect(await ask(Data("{}".utf8)) == Data("{}".utf8))
        let request = try #require(FakeGitHub.request.withLock { $0 })
        #expect(
            request.url?.absoluteString
                == "https://api.github.com/repos/funkekaiser/backfetch/releases/latest")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Backfetch")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en")
        #expect(!request.httpShouldHandleCookies && request.httpBody == nil)
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func errorsAndEndlessAnswersAreNoAnswer() async {
        let good = Data(#"{"tag_name": "v9.0.0"}"#.utf8)
        for status in [403, 404, 429, 500] { #expect(await ask(status: status, good) == nil) }
        let endless = good + Data(repeating: UInt8(ascii: " "), count: 1_000_000)
        #expect(await ask(endless) == nil)
    }
}

import Foundation
import Observation

/// Asks GitHub once a day whether there is a newer version of Backfetch. Whatever goes wrong with that is no news.
@MainActor @Observable
final class NewVersion {
    /// The newer version, such as "1.2.3".
    private(set) var available: String?

    /// Where to get it. Not taken from the answer, so it always leads to our releases.
    var page: URL? {
        available.flatMap {
            URL(string: "https://github.com/funkekaiser/backfetch/releases/tag/v\($0)")
        }
    }

    @ObservationIgnored private let current: String?
    @ObservationIgnored private let memory: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let ask: () async -> Data?

    /// - Parameters:
    ///   - current: the version of this app. Without one, nobody is asked.
    ///   - memory: keeps the time of the last question and the version in the last answer.
    init(
        current: String?, memory: UserDefaults = .standard, clock: @escaping () -> Date = Date.init,
        ask: @escaping () async -> Data? = { await askGitHub() }
    ) {
        self.current = current
        self.memory = memory
        self.clock = clock
        self.ask = ask
        compare()
    }

    #if DEBUG
        /// For demo mode. Asks nobody.
        init(madeUp version: String) {
            current = nil
            memory = .standard
            clock = Date.init
            ask = { nil }
            available = version
        }
    #endif

    /// Looks as long as the app is open.
    func watch() {
        Task {
            while !Task.isCancelled {
                await look()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    /// Asks if the last question was a day ago, whatever came of it.
    func look() async {
        guard current != nil else { return }
        // A date in the future comes from a wrong clock.
        if let asked = memory.object(forKey: "newVersionAsked") as? Date,
            abs(clock().timeIntervalSince(asked)) < 24 * 60 * 60
        {
            return
        }
        memory.set(clock(), forKey: "newVersionAsked")
        guard let answer = await ask(), let latest = Self.version(in: answer) else { return }
        memory.set(latest, forKey: "newVersionLatest")
        compare()
    }

    private func compare() {
        guard let current = current.flatMap(Self.numbers),
            let latest = memory.object(forKey: "newVersionLatest") as? String,
            let numbers = Self.numbers(latest)
        else { return }
        available = current.lexicographicallyPrecedes(numbers) ? latest : nil
    }

    /// The version in the answer of GitHub, whose tag is "v1.2.3". Nil for anything else.
    private static func version(in answer: Data) -> String? {
        let release = try? JSONSerialization.jsonObject(with: answer) as? [String: Any]
        guard let tag = release?["tag_name"] as? String,
            tag.hasPrefix("v"), numbers(String(tag.dropFirst())) != nil
        else { return nil }
        return String(tag.dropFirst())
    }

    private static func numbers(_ version: String) -> [Int]? {
        // At most nine digits, so that each fits into a number.
        guard version.wholeMatch(of: /[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}/) != nil else {
            return nil
        }
        return version.split(separator: ".").compactMap { Int($0) }
    }

    /// The answer of GitHub about our latest release. Tells GitHub nothing about this Mac or its user.
    nonisolated static func askGitHub(
        _ configuration: URLSessionConfiguration = .ephemeral
    ) async -> Data? {
        let address = "https://api.github.com/repos/funkekaiser/backfetch/releases/latest"
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("Backfetch", forHTTPHeaderField: "User-Agent")
        // Otherwise macOS sends the languages of the user.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        // In seconds, for all of it.
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var answer = Data()
            for try await byte in bytes {
                // Far more than GitHub allows for the notes of a release.
                guard answer.count < 1_000_000 else { return nil }
                answer.append(byte)
            }
            return answer
        } catch { return nil }
    }
}

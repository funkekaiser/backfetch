import BackfetchTestSupport
import Foundation

@testable import BackfetchEngine

/// A script in place of `launchctl`, so that nothing reaches the launchd of this Mac. It knows a job after `bootstrap`.
struct FakeLaunchd: Sendable {
    let jobs: LaunchJobs
    private let scratch: Scratch

    init(in scratch: Scratch) throws {
        self.scratch = scratch
        let script = try scratch.writeScript(
            #"""
            cd "$(dirname "$0")" || exit 1
            echo "$*" >>launchctl-calls
            for last; do :; done
            job=$(basename "$last" .plist)
            for answer in "answer-$1" "answer-$1-$job"; do
              [ -f "$answer" ] && exit "$(cat "$answer")"
            done
            case $1 in
              print) [ -f "loaded-$job" ] || exit 113 ;;
              bootout) [ -f "loaded-$job" ] || exit 3; rm "loaded-$job" ;;
              bootstrap) touch "loaded-$job" ;;
            esac
            """#, to: "launchctl")
        jobs = LaunchJobs(
            program: try scratch.fakeApp(), folder: scratch.url.appending(path: "LaunchAgents"),
            launchctl: script)
    }

    /// What it was asked, with all arguments. All of it, or only one command.
    func calls(of command: String = "") -> [String] {
        let text = try? String(contentsOfFile: scratch.path(of: "launchctl-calls"), encoding: .utf8)
        return text?.split(separator: "\n").map(String.init).filter { $0.hasPrefix(command) } ?? []
    }

    func forgetCalls() {
        try? FileManager.default.removeItem(atPath: scratch.path(of: "launchctl-calls"))
    }

    /// From now on, a command fails with this code, or does nothing if that is 0. For all jobs or only for one.
    func answer(_ command: String, _ code: Int = 5, for label: String? = nil) throws {
        try scratch.write("\(code)", to: answerFile(command, label))
    }

    func workAgain(_ command: String, for label: String? = nil) throws {
        try FileManager.default.removeItem(atPath: scratch.path(of: answerFile(command, label)))
    }

    private func answerFile(_ command: String, _ label: String?) -> String {
        "answer-\(command)" + (label.map { "-" + $0 } ?? "")
    }

    /// The labels of the jobs that it knows.
    func loaded() throws -> Set<String> {
        Set(
            try FileManager.default.contentsOfDirectory(atPath: scratch.url.path)
                .filter { $0.hasPrefix("loaded-") }.map { String($0.dropFirst(7)) })
    }

    func load(_ label: String) throws { try scratch.write("", to: "loaded-" + label) }

    func forget(_ label: String) throws {
        try FileManager.default.removeItem(atPath: scratch.path(of: "loaded-" + label))
    }
}

import Darwin
import Foundation

/// Runs the small programs that come with macOS. They print far less than fits into a pipe.
package enum Tool {
    package struct Result {
        package var code: Int32
        package var output: String
        package var errors: String
    }

    /// - Parameter timeout: in seconds. After that, the program is killed.
    static func run(
        _ program: URL, _ arguments: [String], environment: [String: String] = [:],
        timeout: Double
    ) throws -> Result {
        let process = try ChildProcess(
            executable: program.path, arguments: arguments, environment: environment,
            workingDirectory: nil)
        try? process.input.close()
        while !process.waitForExit(seconds: timeout) { process.send(SIGKILL) }
        return Result(
            code: process.exitCode, output: try text(process.output),
            errors: try text(process.errors))
    }

    private static func text(_ stream: FileHandle) throws -> String {
        String(decoding: try stream.readToEnd() ?? Data(), as: UTF8.self)
    }
}

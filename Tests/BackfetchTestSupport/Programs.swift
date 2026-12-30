import Foundation

package struct ProgramFailure: Error {
    package var message: String
    package init(_ message: String) { self.message = message }
}

/// Runs a program to its end, or for at most two minutes. `output` has stdout and stderr together.
@discardableResult
package func runProgram(
    _ program: String, _ arguments: [String], in folder: URL, environment: [String: String] = [:],
    input: String = ""
) throws -> (code: Int32, output: String) {
    let id = UUID().uuidString
    let inputFile = folder.appending(path: ".in-\(id)")
    let outputFile = folder.appending(path: ".out-\(id)")
    try Data(input.utf8).write(to: inputFile)
    try Data().write(to: outputFile)
    defer {
        try? FileManager.default.removeItem(at: inputFile)
        try? FileManager.default.removeItem(at: outputFile)
    }
    let process = Process()
    process.executableURL = URL(filePath: program)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.environment = environment
    process.standardInput = try FileHandle(forReadingFrom: inputFile)
    let output = try FileHandle(forWritingTo: outputFile)
    process.standardOutput = output
    process.standardError = output
    try process.run()
    // Only against hanging for ever: on a busy Mac, making a disk image can take more than half a minute.
    let stop = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: stop)
    defer { stop.cancel() }
    process.waitUntilExit()
    return (process.terminationStatus, try String(contentsOf: outputFile, encoding: .utf8))
}

/// The same, but it has to end well. Returns the output.
@discardableResult
package func output(
    of program: String, _ arguments: [String],
    in folder: URL = FileManager.default.temporaryDirectory, environment: [String: String] = [:],
    input: String = ""
) throws -> String {
    let result = try runProgram(
        program, arguments, in: folder, environment: environment, input: input)
    guard result.code == 0 else { throw ProgramFailure(result.output) }
    return result.output
}

/// Another process that has the lock of this file and does nothing more until it is killed.
package func startProcess(thatLocks file: URL) throws -> Process {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/perl")
    process.arguments = [
        "-e",
        "use Fcntl ':flock'; $| = 1; open(F, '>>', $ARGV[0]); flock(F, LOCK_EX) or die; print 1; sleep",
        file.path,
    ]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    guard try output.fileHandleForReading.read(upToCount: 1)?.isEmpty == false else {
        throw ProgramFailure("the lock was not free")
    }
    return process
}

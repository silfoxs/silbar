import Darwin
import Foundation

/// Runs a system tool off the main thread. A file lets the child write even when
/// its output is larger than a pipe buffer.
enum LocalCommand {
    enum Failure: Error {
        case timedOut
        case unsuccessful
    }

    static func run(_ executable: String, arguments: [String], timeout: Duration) throws -> Data {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SilBarCommand-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }

        let outputURL = directory.appendingPathComponent("output")
        try Data().write(to: outputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while process.isRunning, clock.now < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            let terminationDeadline = clock.now + .milliseconds(200)
            while process.isRunning, clock.now < terminationDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw Failure.timedOut
        }
        guard process.terminationStatus == 0 else { throw Failure.unsuccessful }
        return try Data(contentsOf: outputURL)
    }
}

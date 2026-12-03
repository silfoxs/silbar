import Darwin
import Foundation
import OSLog

/// Runs in a separate instance of the current executable while the app restarts.
enum UpdateInstaller {
    static let installArgument = "--silbar-install-update"
    static let startupArgument = "--silbar-update-startup"
    static let rollbackArgument = "--silbar-update-rolled-back"
    static let stagingPrefix = ".SilBarUpdate-"
    private static let log = Logger(subsystem: "com.silfoxs.silbar", category: "installer")

    static func stagingDirectory(from path: String, nextTo app: URL) -> URL? {
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard directory.deletingLastPathComponent().resolvingSymlinksInPath() ==
                app.deletingLastPathComponent().resolvingSymlinksInPath(),
              directory.lastPathComponent.hasPrefix(stagingPrefix),
              UUID(uuidString: String(directory.lastPathComponent.dropFirst(stagingPrefix.count))) != nil else {
            return nil
        }
        return directory
    }

    static func signalStartup(_ fileName: String, arguments: [String] = CommandLine.arguments) {
        guard arguments.count == 3, arguments[1] == startupArgument,
              let directory = stagingDirectory(from: arguments[2], nextTo: Bundle.main.bundleURL) else { return }
        do {
            try Data(String(getpid()).utf8).write(to: directory.appendingPathComponent(fileName), options: .atomic)
        } catch {
            log.error("Could not record update startup: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func install(arguments: [String]) -> Bool {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app", arguments.count == 4,
              let directory = stagingDirectory(from: arguments[2], nextTo: app),
              let previousPID = pid_t(arguments[3]), previousPID > 0 else { return false }

        guard wait(seconds: 30, until: { kill(previousPID, 0) != 0 && errno == ESRCH }) else {
            log.error("Previous instance did not exit for update")
            try? FileManager.default.removeItem(at: directory)
            return false
        }
        let result = replaceApp(app, in: directory) {
            let readyURL = directory.appendingPathComponent("ready")
            if launch(app, arguments: [startupArgument, directory.path]),
               wait(seconds: 20, until: {
                   guard let readyPID = readPID(at: readyURL) else { return false }
                   return readyPID == readPID(at: directory.appendingPathComponent("started")) && kill(readyPID, 0) == 0
               }) {
                return true
            }
            stopFailedLaunch(of: app, at: directory.appendingPathComponent("started"))
            return false
        }
        if result == .installed { return true }
        if result != .recoveryNeeded { _ = launch(app, arguments: [rollbackArgument]) }
        return false
    }

    enum ReplacementResult: Equatable {
        case installed, replacementFailed, restored, recoveryNeeded
    }

    static func replaceApp(_ app: URL, in directory: URL, startNewVersion: () -> Bool) -> ReplacementResult {
        let stagedApp = directory.appendingPathComponent(app.lastPathComponent, isDirectory: true)
        guard swap(app, stagedApp) else {
            log.error("Could not replace application during update: errno \(errno)")
            try? FileManager.default.removeItem(at: directory)
            return .replacementFailed
        }
        if startNewVersion() {
            try? FileManager.default.removeItem(at: directory)
            return .installed
        }

        log.error("Updated application failed to start. Restoring previous version.")
        guard swap(app, stagedApp) else {
            log.error("Could not restore previous app from \(stagedApp.path, privacy: .private): errno \(errno)")
            return .recoveryNeeded
        }
        try? FileManager.default.removeItem(at: directory)
        return .restored
    }

    private static func stopFailedLaunch(of app: URL, at marker: URL) {
        guard let pid = readPID(at: marker) else { return }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return }
        let executablePath = String(decoding: path.prefix(Int(length)).prefix { $0 != 0 }
            .map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard executablePath == app.resolvingSymlinksInPath().path + "/Contents/MacOS/SilBar" else { return }
        kill(pid, SIGTERM)
        _ = wait(seconds: 1, until: { kill(pid, 0) != 0 })
    }

    private static func readPID(at url: URL) -> pid_t? {
        guard let data = try? String(contentsOf: url, encoding: .utf8),
              let pid = pid_t(data), pid > 0 else { return nil }
        return pid
    }

    private static func swap(_ app: URL, _ stagedApp: URL) -> Bool {
        renameatx_np(AT_FDCWD, app.path, AT_FDCWD, stagedApp.path, UInt32(RENAME_SWAP)) == 0
    }

    private static func launch(_ app: URL, arguments: [String]) -> Bool {
        do {
            _ = try LocalCommand.run("/usr/bin/open", arguments: ["-n", "-g", app.path, "--args"] + arguments,
                                     timeout: .seconds(10))
            return true
        } catch {
            log.error("Could not open SilBar: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func wait(seconds: Int, until condition: () -> Bool) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(seconds)
        while !condition() {
            guard clock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }
}

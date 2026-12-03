import AppKit
import Combine
import Foundation
import OSLog

@MainActor
final class UpdateManager: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case updateAvailable
        case downloading
        case installing
        case upToDate
        case failed
    }

    struct Release: Identifiable, Sendable {
        let version: String
        let tagName: String
        let downloadURL: URL
        let expectedSHA256: String

        var id: String { tagName }
    }

    struct GitHubRelease: Decodable, Sendable {
        struct Asset: Decodable, Sendable {
            let name: String
            let browserDownloadURL: URL
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case digest
            }
        }

        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var downloadProgress = 0.0
    @Published private(set) var statusMessage: String?
    @Published var pendingRelease: Release?
    @Published private(set) var manualInstallURL: URL?

    let currentVersion: String

    private let log = Logger(subsystem: "com.silfoxs.silbar", category: "update")
    private let repository = "silfoxs/silbar"
    private var downloadingRelease: Release?
    private(set) var downloadTask: URLSessionDownloadTask?
    private let configuration: URLSessionConfiguration
    private lazy var downloadSession = URLSession(
        configuration: configuration,
        delegate: self,
        delegateQueue: nil
    )

    private static let downloadConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 300
        return configuration
    }()

    override convenience init() {
        self.init(downloadConfiguration: Self.downloadConfiguration)
    }

    init(downloadConfiguration: URLSessionConfiguration) {
        configuration = downloadConfiguration
        currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "开发版本"
        super.init()
        if CommandLine.arguments.dropFirst().first == UpdateInstaller.rollbackArgument {
            phase = .failed
            statusMessage = "更新未完成，已恢复到上一个版本"
        }
    }

    var isBusy: Bool {
        phase == .checking || phase == .downloading || phase == .installing
    }

    func checkForUpdates() async {
        guard !isBusy else { return }

        manualInstallURL = nil
        phase = .checking
        statusMessage = "正在检查更新…"
        pendingRelease = nil

        do {
            var request = URLRequest(
                url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
            )
            request.timeoutInterval = 15
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("SilBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw UpdateError.invalidResponse
            }
            guard httpResponse.statusCode == 200 else {
                throw UpdateError.githubStatus(httpResponse.statusCode)
            }

            let githubRelease = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let latestVersion = Self.version(from: githubRelease.tagName)

            guard Self.isNewer(latestVersion, than: currentVersion) else {
                phase = .upToDate
                statusMessage = "当前已是最新版本"
                return
            }

            guard let asset = Self.preferredDiskImage(in: githubRelease.assets) else {
                throw UpdateError.missingInstaller
            }
            guard let expectedSHA256 = Self.normalizedSHA256(asset.digest) else {
                throw UpdateError.missingChecksum
            }

            let release = Release(
                version: latestVersion,
                tagName: githubRelease.tagName,
                downloadURL: asset.browserDownloadURL,
                expectedSHA256: expectedSHA256
            )
            phase = .updateAvailable
            statusMessage = "发现新版本 \(latestVersion)"
            pendingRelease = release
        } catch {
            fail(error)
        }
    }

    func downloadAndInstall(_ release: Release) {
        guard !isBusy else { return }

        pendingRelease = nil
        downloadingRelease = release
        manualInstallURL = nil
        downloadProgress = 0
        phase = .downloading
        statusMessage = "正在下载 SilBar \(release.version)…"

        var request = URLRequest(url: release.downloadURL)
        request.timeoutInterval = 300
        request.setValue("SilBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let task = downloadSession.downloadTask(with: request)
        downloadTask = task
        task.resume()
    }

    func cancelDownload() {
        guard phase == .downloading else { return }

        downloadTask?.cancel()
        downloadTask = nil
        downloadingRelease = nil
        phase = .idle
        statusMessage = "已取消更新"
        downloadProgress = 0
    }

    func isCurrentDownload(_ taskID: Int) -> Bool {
        phase == .downloading && downloadTask?.taskIdentifier == taskID
    }

    private func finishDownload(at diskImageURL: URL, taskID: Int) {
        guard isCurrentDownload(taskID) else {
            try? FileManager.default.removeItem(at: diskImageURL)
            return
        }

        guard let release = downloadingRelease else {
            try? FileManager.default.removeItem(at: diskImageURL)
            fail(UpdateError.invalidDownload)
            return
        }

        downloadTask = nil
        downloadingRelease = nil
        downloadProgress = 1
        phase = .installing
        statusMessage = "正在准备安装…"

        let destinationAppURL = Bundle.main.bundleURL
        let expectedBundleIdentifier = Bundle.main.bundleIdentifier ?? "com.silfoxs.silbar"

        guard destinationAppURL.pathExtension == "app" else {
            try? FileManager.default.removeItem(at: diskImageURL)
            manualInstallURL = release.downloadURL
            fail(UpdateError.notRunningFromAppBundle)
            return
        }

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let stagingDirectory = try Self.prepareUpdate(
                        diskImageURL: diskImageURL,
                        destinationAppURL: destinationAppURL,
                        expectedBundleIdentifier: expectedBundleIdentifier,
                        expectedVersion: release.version,
                        expectedSHA256: release.expectedSHA256
                    )
                    do {
                        try Self.launchInstaller(stagingDirectory)
                    } catch {
                        try? FileManager.default.removeItem(at: stagingDirectory)
                        throw error
                    }
                }.value

                statusMessage = "即将重启并完成安装…"
                NSApp.terminate(nil)
            } catch {
                if case UpdateError.destinationNotWritable = error {
                    manualInstallURL = release.downloadURL
                }
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        log.error("Update failed in \(String(describing: self.phase), privacy: .public): \(error.localizedDescription, privacy: .public)")
        downloadTask = nil
        phase = .failed
        statusMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        downloadingRelease = nil
    }

    nonisolated private static func prepareUpdate(
        diskImageURL: URL,
        destinationAppURL: URL,
        expectedBundleIdentifier: String,
        expectedVersion: String,
        expectedSHA256: String
    ) throws -> URL {
        defer { try? FileManager.default.removeItem(at: diskImageURL) }
        let destinationDirectory = destinationAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: destinationDirectory.path) else {
            throw UpdateError.destinationNotWritable
        }

        let checksumOutput = try run(
            "/usr/bin/shasum",
            arguments: ["-a", "256", diskImageURL.path]
        )
        let actualSHA256 = String(data: checksumOutput, encoding: .utf8)?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
        guard actualSHA256?.lowercased() == expectedSHA256.lowercased() else {
            throw UpdateError.checksumMismatch
        }

        let mountURL = try mount(diskImageURL: diskImageURL)
        defer { unmount(mountURL) }

        let sourceAppURL = mountURL.appendingPathComponent("SilBar.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceAppURL.path) else {
            throw UpdateError.missingAppInInstaller
        }
        try validateApp(sourceAppURL, expectedBundleIdentifier: expectedBundleIdentifier, expectedVersion: expectedVersion)

        let stagingDirectory = destinationDirectory
            .appendingPathComponent(UpdateInstaller.stagingPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch let error as CocoaError where error.code == .fileWriteNoPermission || error.code == .fileWriteVolumeReadOnly {
            throw UpdateError.destinationNotWritable
        }

        do {
            let stagedApp = stagingDirectory.appendingPathComponent(destinationAppURL.lastPathComponent, isDirectory: true)
            _ = try run("/usr/bin/ditto", arguments: [sourceAppURL.path, stagedApp.path])
            try validateApp(stagedApp, expectedBundleIdentifier: expectedBundleIdentifier, expectedVersion: expectedVersion)
            return stagingDirectory
        } catch {
            try? FileManager.default.removeItem(at: stagingDirectory)
            throw error
        }
    }

    nonisolated private static func validateApp(
        _ appURL: URL, expectedBundleIdentifier: String, expectedVersion: String
    ) throws {
        guard let bundle = Bundle(url: appURL), bundle.bundleIdentifier == expectedBundleIdentifier else {
            throw UpdateError.bundleIdentifierMismatch
        }
        guard bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == expectedVersion else {
            throw UpdateError.versionMismatch
        }
        _ = try run("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
    }

    nonisolated private static func mount(diskImageURL: URL) throws -> URL {
        let mountURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SilBarMount-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            _ = try run("/usr/bin/hdiutil", arguments: ["attach", diskImageURL.path, "-nobrowse", "-readonly",
                                                       "-mountpoint", mountURL.path])
            return mountURL
        } catch {
            unmount(mountURL)
            throw UpdateError.cannotMountInstaller
        }
    }

    nonisolated private static func unmount(_ url: URL) {
        _ = try? run("/usr/bin/hdiutil", arguments: ["detach", url.path, "-force"])
        _ = rmdir(url.path)
    }

    nonisolated private static func launchInstaller(_ stagingDirectory: URL) throws {
        guard let executable = Bundle.main.executableURL else { throw UpdateError.notRunningFromAppBundle }
        let process = Process()
        process.executableURL = executable
        process.arguments = [UpdateInstaller.installArgument, stagingDirectory.path,
                             String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    nonisolated private static func run(_ executable: String, arguments: [String]) throws -> Data {
        do {
            return try LocalCommand.run(executable, arguments: arguments, timeout: .seconds(30))
        } catch LocalCommand.Failure.timedOut {
            throw UpdateError.commandTimedOut(executable)
        } catch {
            throw UpdateError.commandFailed(executable)
        }
    }

    nonisolated static func version(from tagName: String) -> String {
        guard let firstDigit = tagName.firstIndex(where: { $0.isNumber }) else {
            return tagName
        }
        return String(tagName[firstDigit...])
    }

    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        candidate.compare(current, options: .numeric) == .orderedDescending
    }

    nonisolated private static func normalizedSHA256(_ digest: String?) -> String? {
        guard let digest else { return nil }
        let value = digest
            .replacingOccurrences(of: "sha256:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard value.count == 64, value.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return value
    }

    nonisolated private static func preferredDiskImage(in assets: [GitHubRelease.Asset]) -> GitHubRelease.Asset? {
        let diskImages = assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        let architecture: String
#if arch(arm64)
        architecture = "arm64"
#elseif arch(x86_64)
        architecture = "x86_64"
#else
        architecture = ""
#endif
        if let universal = diskImages.first(where: { $0.name.lowercased().contains("universal") }) {
            return universal
        }
        if let native = diskImages.first(where: {
            !architecture.isEmpty && $0.name.lowercased().contains(architecture)
        }) {
            return native
        }
        guard diskImages.count == 1 else { return nil }
        let onlyAssetName = diskImages[0].name.lowercased()
        let namesAnArchitecture = onlyAssetName.contains("arm64") || onlyAssetName.contains("x86_64")
        return namesAnArchitecture ? nil : diskImages[0]
    }

}

extension UpdateManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let taskID = downloadTask.taskIdentifier
        let progress = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentDownload(taskID) else { return }
            self.downloadProgress = progress
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        do {
            guard
                let response = downloadTask.response as? HTTPURLResponse,
                (200..<300).contains(response.statusCode)
            else {
                throw UpdateError.invalidResponse
            }
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("SilBar-Update-\(UUID().uuidString).dmg")
            try FileManager.default.moveItem(at: location, to: destination)
            Task { @MainActor [weak self] in
                guard let self else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                self.finishDownload(at: destination, taskID: taskID)
            }
        } catch {
            Task { @MainActor [weak self] in
                guard let self, self.isCurrentDownload(taskID) else { return }
                self.fail(error)
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let taskID = task.taskIdentifier
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentDownload(taskID) else { return }
            self.fail(error)
        }
    }
}

private enum UpdateError: LocalizedError {
    case invalidResponse
    case githubStatus(Int)
    case missingInstaller
    case missingChecksum
    case invalidDownload
    case notRunningFromAppBundle
    case cannotMountInstaller
    case missingAppInInstaller
    case bundleIdentifierMismatch
    case versionMismatch
    case checksumMismatch
    case destinationNotWritable
    case commandFailed(String)
    case commandTimedOut(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "GitHub 返回了无效响应"
        case .githubStatus(let status):
            status == 404 ? "暂未找到已发布的版本" : "检查更新失败（GitHub HTTP \(status)）"
        case .missingInstaller:
            "最新版本没有适用于当前 Mac 的 DMG 安装包"
        case .missingChecksum:
            "最新版本缺少有效的 SHA-256 校验值"
        case .invalidDownload:
            "下载状态无效，请重新检查更新"
        case .notRunningFromAppBundle:
            "请从 SilBar.app 启动后再更新"
        case .cannotMountInstaller:
            "无法打开下载的安装包"
        case .missingAppInInstaller:
            "安装包中没有找到 SilBar.app"
        case .bundleIdentifierMismatch:
            "安装包的应用标识不匹配"
        case .versionMismatch:
            "安装包版本与 GitHub Release 不匹配"
        case .checksumMismatch:
            "安装包校验失败，请重新下载"
        case .destinationNotWritable:
            "当前安装位置不可写，请确认当前用户有权限替换 SilBar.app"
        case .commandFailed(let message):
            "更新安装失败：\(message)"
        case .commandTimedOut(let command):
            "更新安装超时：\(command)"
        }
    }
}

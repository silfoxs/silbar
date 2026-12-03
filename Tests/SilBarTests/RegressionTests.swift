import AppKit
import Testing
@testable import SilBar

struct RegressionTests {
    @Test func testCPUWeightsTickCountsAndPreservesCorePositions() throws {
        let empty = CPUInfo(user: 0, system: 0, idle: 0, nice: 0)
        let result = try #require(SystemStatsProvider.usage(from: [empty, empty, empty], to: [
            CPUInfo(user: 10, system: 0, idle: 0, nice: 0),
            CPUInfo(user: 0, system: 0, idle: 90, nice: 0),
            empty
        ]))
        #expect(result.overall == 10)
        #expect(result.cores == [100, 0, 0])
        #expect(SystemStatsProvider.usage(from: [empty], to: []) == nil)

        let wrapped = try #require(SystemStatsProvider.usage(from: [
            CPUInfo(user: UInt32.max, system: 0, idle: 10, nice: 0)
        ], to: [CPUInfo(user: 2, system: 0, idle: 13, nice: 0)]))
        #expect(wrapped.overall == 50)
    }

    @Test func testNetworkIgnoresNewRemovedAndResetInterfaces() {
        let previous: [String: InterfaceBytes] = [
            "en0": .init(upload: 100, download: 1_000),
            "en1": .init(upload: 30, download: 40),
            "en2": .init(upload: 9_000, download: 9_000)
        ]
        let current: [String: InterfaceBytes] = [
            "en0": .init(upload: 200, download: 1_400),
            "en1": .init(upload: 1, download: 200),
            "en3": .init(upload: 500, download: 900)
        ]
        #expect(NetworkInterfaceSampler.speed(from: previous, to: current, over: .seconds(2)) ==
                InterfaceBytes(upload: 50, download: 200))
        #expect(NetworkInterfaceSampler.speed(from: previous, to: current, over: .zero) == nil)
    }

    @Test func testMetricReadingKeepsLastSuccessfulValue() {
        var reading = MetricReading<Int>()
        reading.record(nil, warmingUp: true)
        #expect(reading.value == nil)
        #expect(!reading.unavailable)
        reading.record(0)
        let sampledAt = reading.sampledAt
        reading.record(nil)
        #expect(reading.value == 0)
        #expect(reading.sampledAt == sampledAt)
        #expect(reading.isStale)
        reading.record(1)
        #expect(!reading.isStale)
    }

    @MainActor
    @Test func testClipboardPausesClearsAndIgnoresSensitiveAndLargeText() {
        let pasteboard = TestPasteboard()
        let store = ClipboardHistoryStore(pasteboard: pasteboard, isEnabled: false)
        defer { store.setEnabled(false) }

        func copy(_ text: String, concealed: Bool = false) {
            _ = pasteboard.clearContents()
            _ = pasteboard.setString(text, forType: .string)
            if concealed { pasteboard.types?.append(.init("org.nspasteboard.ConcealedType")) }
            store.captureIfChanged()
        }

        copy("disabled")
        store.setEnabled(true)
        store.captureIfChanged()
        #expect(store.entries.isEmpty)
        copy("normal")
        #expect(store.entries.map(\.text) == ["normal"])
        copy("sensitive", concealed: true)
        copy(String(repeating: "字", count: ClipboardHistoryStore.maximumTextBytes / 3 + 1))
        store.togglePause()
        copy("paused")
        store.togglePause()
        store.captureIfChanged()
        #expect(store.entries.map(\.text) == ["normal"])
        store.clear()
        store.captureIfChanged()
        #expect(store.entries.isEmpty)
    }

    @MainActor
    @Test func testCancelledDownloadCallbacksDoNotMutateRetry() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingDownload.self]
        let manager = UpdateManager(downloadConfiguration: configuration)
        let release = UpdateManager.Release(version: "0.3.9", tagName: "Silbar-v0.3.9",
                                            downloadURL: URL(string: "https://silbar.invalid/update.dmg")!,
                                            expectedSHA256: String(repeating: "0", count: 64))
        manager.downloadAndInstall(release)
        let first = try #require(manager.downloadTask)
        manager.cancelDownload()
        manager.downloadAndInstall(release)
        let retry = try #require(manager.downloadTask)
        defer { manager.cancelDownload() }

        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        manager.urlSession(session, downloadTask: first, didWriteData: 60, totalBytesWritten: 60,
                           totalBytesExpectedToWrite: 100)
        manager.urlSession(session, task: first, didCompleteWithError: URLError(.cancelled))
        try await Task.sleep(for: .milliseconds(30))
        #expect(!manager.isCurrentDownload(first.taskIdentifier))
        #expect(manager.isCurrentDownload(retry.taskIdentifier))
        #expect(manager.phase == .downloading)
        #expect(manager.downloadProgress == 0)
    }

    @Test func testReplacementKeepsBackupUntilConfirmedAndRollsBackOnFailure() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("SilBar.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let installed = app.appendingPathComponent("version")
        try Data("old".utf8).write(to: installed)

        for confirmed in [false, true] {
            let stage = root.appendingPathComponent(UpdateInstaller.stagingPrefix + UUID().uuidString)
            let stagedApp = stage.appendingPathComponent(app.lastPathComponent)
            let stagedFile = stagedApp.appendingPathComponent("version")
            try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: stagedFile)
            let result = UpdateInstaller.replaceApp(app, in: stage) {
                #expect((try? String(contentsOf: installed, encoding: .utf8)) == "new")
                #expect((try? String(contentsOf: stagedFile, encoding: .utf8)) == "old")
                return confirmed
            }
            #expect(result == (confirmed ? .installed : .restored))
            #expect(try String(contentsOf: installed, encoding: .utf8) == (confirmed ? "new" : "old"))
            #expect(!fm.fileExists(atPath: stage.path))
        }
    }

    @Test func testCommandOutputCanExceedPipeCapacity() throws {
        let data = try LocalCommand.run("/usr/bin/head", arguments: ["-c", "262144", "/dev/zero"], timeout: .seconds(2))
        #expect(data.count == 262_144)
    }

    @Test func testTemperatureDecodesLittleEndianFloatAndAveragesPlausibleSensors() throws {
        let flt = try #require(CPUTemperatureSampler.decodeSMCTemperature(type: "flt ", bytes: [0x39, 0x62, 0x46, 0x42]))
        #expect(abs(flt - 49.59592) < 0.01)

        let previouslyBogus112 = try #require(
            CPUTemperatureSampler.decodeSMCTemperature(type: "flt ", bytes: [0x42, 0xe0, 0x46, 0x42])
        )
        #expect(abs(previouslyBogus112 - 49.719) < 0.01)

        let sp78 = try #require(CPUTemperatureSampler.decodeSMCTemperature(type: "sp78", bytes: [0x32, 0x80]))
        #expect(sp78 == 50.5)

        let average = try #require(CPUTemperatureSampler.averageTemperature([0, 48, 52, 200]))
        #expect(average == 50)
        #expect(CPUTemperatureSampler.averageTemperature([0, 150]) == nil)
    }
}

@MainActor
private final class TestPasteboard: ClipboardPasteboard {
    var changeCount = 0
    var types: [NSPasteboard.PasteboardType]?
    private var text: String?

    func string(forType type: NSPasteboard.PasteboardType) -> String? { text }

    func clearContents() -> Int {
        text = nil
        types = nil
        changeCount += 1
        return changeCount
    }

    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        text = string
        types = [type]
        return true
    }
}

private final class PendingDownload: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

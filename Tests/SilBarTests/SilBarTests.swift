import Foundation
import Testing
@testable import SilBar

struct SilBarTests {
    @Test func byteFormatterUsesBinaryUnits() {
        #expect(ByteFormatter.size(0) == "0 B")
        #expect(ByteFormatter.size(1_024) == "1.0 KB")
        #expect(ByteFormatter.size(1_536) == "1.5 KB")
        #expect(ByteFormatter.speed(0) == "0.0 KB/s")
        #expect(ByteFormatter.speed(512) == "0.5 KB/s")
        #expect(ByteFormatter.speed(1_024) == "1.0 KB/s")
    }

    @Test func versionParsingAndComparison() {
        #expect(UpdateManager.version(from: "Silbar-v1.2.3") == "1.2.3")
        #expect(UpdateManager.isNewer("1.10.0", than: "1.9.0"))
        #expect(!UpdateManager.isNewer("1.2.0", than: "1.2.0"))
    }

    @Test func statusBarPreferencesPreservesOrderAndAddsNewMetrics() throws {
        let suiteName = "SilBarTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(["memory", "memory", "unknown"], forKey: StatusBarPreferences.metricOrder)

        #expect(StatusBarPreferences.orderedMetricKinds(defaults: defaults) == [.memory, .network, .cpu, .temp, .storage])
    }
}

import XCTest
@testable import SilBar

final class SilBarTests: XCTestCase {
    func testByteFormatterUsesBinaryUnits() {
        XCTAssertEqual(ByteFormatter.size(0), "0 B")
        XCTAssertEqual(ByteFormatter.size(1_024), "1.0 KB")
        XCTAssertEqual(ByteFormatter.size(1_536), "1.5 KB")
        XCTAssertEqual(ByteFormatter.speed(0), "0.0 KB/s")
        XCTAssertEqual(ByteFormatter.speed(512), "0.5 KB/s")
        XCTAssertEqual(ByteFormatter.speed(1_024), "1.0 KB/s")
    }

    func testVersionParsingAndComparison() {
        XCTAssertEqual(UpdateManager.version(from: "Silbar-v1.2.3"), "1.2.3")
        XCTAssertTrue(UpdateManager.isNewer("1.10.0", than: "1.9.0"))
        XCTAssertFalse(UpdateManager.isNewer("1.2.0", than: "1.2.0"))
    }

    func testStatusBarPreferencesPreservesOrderAndAddsNewMetrics() {
        let suiteName = "SilBarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        defaults.set(["memory", "memory", "unknown"], forKey: StatusBarPreferences.metricOrder)

        XCTAssertEqual(
            StatusBarPreferences.orderedMetricKinds(defaults: defaults),
            [.memory, .network, .cpu, .temp, .storage]
        )
    }
}

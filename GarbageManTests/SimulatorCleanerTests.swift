import XCTest

final class SimulatorCleanerTests: XCTestCase {

    func testParsesUnavailableDevices() {
        let json = """
        {
          "devices" : {
            "com.apple.CoreSimulator.SimRuntime.iOS-17-0" : [
              { "udid" : "BBB", "isAvailable" : false, "name" : "iPhone 15" },
              { "udid" : "AAA", "isAvailable" : false, "name" : "iPad" }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-0" : [
              { "udid" : "CCC", "isAvailable" : true, "name" : "iPhone 17 Pro" }
            ]
          }
        }
        """
        XCTAssertEqual(SimulatorCleaner.unavailableUDIDs(fromSimctlJSON: Data(json.utf8)), ["AAA", "BBB"])
    }

    func testEmptyListing() {
        let json = #"{ "devices" : { "com.apple.CoreSimulator.SimRuntime.iOS-27-0" : [ ] } }"#
        XCTAssertTrue(SimulatorCleaner.unavailableUDIDs(fromSimctlJSON: Data(json.utf8)).isEmpty)
    }

    func testGarbageInput() {
        XCTAssertTrue(SimulatorCleaner.unavailableUDIDs(fromSimctlJSON: Data("not json".utf8)).isEmpty)
    }

    // MARK: - Delete outcome

    private func makeDevices() throws -> (root: URL, big: URL, small: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManSims-\(UUID().uuidString)")
        let big = root.appending(path: "BIG")
        let small = root.appending(path: "SMALL")
        for dir in [big, small] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data(count: 1024 * 1024).write(to: big.appending(path: "data.img"))
        try Data(count: 4096).write(to: small.appending(path: "data.img"))
        return (root, big, small)
    }

    func testReclaimedBytesAreSizesOfRemovedDevicesOnly() async throws {
        let (root, big, small) = try makeDevices()
        defer { try? FileManager.default.removeItem(at: root) }
        let smallSize = await CacheScanner.size(of: small)
        XCTAssertGreaterThan(smallSize, 0)

        // simctl lists whatever device folders still exist; the delete
        // removes only the small device and the big one stays.
        let outcome = await SimulatorCleaner.deleteUnavailable(
            listDevices: { [big, small].filter { FileManager.default.fileExists(atPath: $0.path) } },
            runDelete: {
                try? FileManager.default.removeItem(at: small)
                return 0
            }
        )

        XCTAssertEqual(outcome.succeeded, 1)
        XCTAssertEqual(outcome.failed, 1)
        // A share by device count would report about half of 1 MB here.
        XCTAssertEqual(outcome.bytesReclaimed, smallSize)
        XCTAssertNil(outcome.errorMessage)
    }

    func testDeviceStillOnDiskIsNotCountedAsReclaimed() async throws {
        let (root, big, small) = try makeDevices()
        defer { try? FileManager.default.removeItem(at: root) }

        // simctl stops listing the big device but its folder is still there.
        var deleted = false
        let outcome = await SimulatorCleaner.deleteUnavailable(
            listDevices: { deleted ? [small] : [big, small] },
            runDelete: { deleted = true; return 0 }
        )

        XCTAssertEqual(outcome.succeeded, 1)
        XCTAssertEqual(outcome.failed, 1)
        XCTAssertEqual(outcome.bytesReclaimed, 0)
    }

    func testLaunchFailureReclaimsNothing() async throws {
        let (root, big, small) = try makeDevices()
        defer { try? FileManager.default.removeItem(at: root) }

        let outcome = await SimulatorCleaner.deleteUnavailable(
            listDevices: { [big, small] },
            runDelete: { nil }
        )

        XCTAssertEqual(outcome, CustomCleanOutcome(
            succeeded: 0, failed: 2, bytesReclaimed: 0, errorMessage: "xcrun simctl is not available."
        ))
    }

    func testNoUnavailableDevicesSkipsDelete() async {
        var ran = false
        let outcome = await SimulatorCleaner.deleteUnavailable(
            listDevices: { [] },
            runDelete: { ran = true; return 0 }
        )
        XCTAssertFalse(ran)
        XCTAssertEqual(outcome, CustomCleanOutcome(succeeded: 0, failed: 0, errorMessage: nil))
    }
}

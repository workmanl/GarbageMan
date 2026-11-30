import XCTest

final class SystemMonitorMemoryTests: XCTestCase {

    private let page: UInt64 = 16_384
    private let total: UInt64 = 32 * 1_073_741_824

    func test_used_is_app_plus_wired_plus_compressed() {
        let used = SystemMonitor.usedMemoryBytes(
            anonymousPages: 600_000,
            purgeablePages: 10_000,
            wiredPages: 250_000,
            compressorPages: 400_000,
            pageSize: page,
            totalBytes: total
        )
        XCTAssertEqual(used, (590_000 + 250_000 + 400_000) * page)
    }

    func test_file_cache_is_not_counted() {
        // The inputs take no active/inactive/file-backed counts, so a Mac
        // with a big file cache reports the same used memory as one without.
        // Before this fix, half the inactive queue (mostly cached files) and
        // every file-backed page on the active queue counted as used.
        let used = SystemMonitor.usedMemoryBytes(
            anonymousPages: 100_000,
            purgeablePages: 0,
            wiredPages: 50_000,
            compressorPages: 0,
            pageSize: page,
            totalBytes: total
        )
        XCTAssertEqual(used, 150_000 * page)
    }

    func test_purgeable_larger_than_anonymous_does_not_underflow() {
        let used = SystemMonitor.usedMemoryBytes(
            anonymousPages: 5,
            purgeablePages: 9,
            wiredPages: 2,
            compressorPages: 1,
            pageSize: page,
            totalBytes: total
        )
        XCTAssertEqual(used, 3 * page)
    }

    func test_used_is_capped_at_physical_memory() {
        let used = SystemMonitor.usedMemoryBytes(
            anonymousPages: 3_000_000,
            purgeablePages: 0,
            wiredPages: 0,
            compressorPages: 0,
            pageSize: page,
            totalBytes: total
        )
        XCTAssertEqual(used, total)
    }

    @MainActor
    func test_live_refresh_reports_sane_memory() {
        let monitor = SystemMonitor()
        monitor.refresh()
        let s = monitor.snapshot
        XCTAssertEqual(s.memoryTotalBytes, ProcessInfo.processInfo.physicalMemory)
        XCTAssertGreaterThan(s.memoryUsedBytes, 0)
        XCTAssertLessThanOrEqual(s.memoryUsedBytes, s.memoryTotalBytes)
    }
}

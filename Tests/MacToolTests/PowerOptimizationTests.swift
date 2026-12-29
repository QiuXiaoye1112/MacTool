import XCTest
@testable import MacTool

final class PowerOptimizationTests: XCTestCase {
    func testStatusBarRenderStateLayoutKeyStability() {
        let first = StatusBarRenderState(
            powerText: "12.3W",
            downloadText: "↓1.2K",
            uploadText: "↑340B",
            symbolName: "battery.100"
        )
        let textOnlyUpdate = StatusBarRenderState(
            powerText: "14.8W",
            downloadText: "↓5.6M",
            uploadText: "↑890K",
            symbolName: "powerplug.fill"
        )
        let hiddenNetwork = StatusBarRenderState(
            powerText: "14.8W",
            downloadText: nil,
            uploadText: nil,
            symbolName: "powerplug.fill"
        )
        let hiddenIcon = StatusBarRenderState(
            powerText: "14.8W",
            downloadText: nil,
            uploadText: nil,
            symbolName: nil
        )

        XCTAssertEqual(first, StatusBarRenderState(
            powerText: "12.3W",
            downloadText: "↓1.2K",
            uploadText: "↑340B",
            symbolName: "battery.100"
        ))
        XCTAssertNotEqual(first, textOnlyUpdate)
        XCTAssertEqual(first.layoutKey, textOnlyUpdate.layoutKey)
        XCTAssertNotEqual(textOnlyUpdate.layoutKey, hiddenNetwork.layoutKey)
        XCTAssertNotEqual(hiddenNetwork.layoutKey, hiddenIcon.layoutKey)
        XCTAssertEqual(
            hiddenNetwork.layoutKey,
            StatusBarLayoutKey(showsIcon: true, showsPower: true, showsNetwork: false)
        )
    }

    func testRealtimeCadenceResolution() {
        XCTAssertNil(
            RealtimeCadence.resolve(showPower: true, showNetworkSpeed: true, isDisplayActive: false)
        )
        XCTAssertNil(
            RealtimeCadence.resolve(showPower: false, showNetworkSpeed: false, isDisplayActive: true)
        )

        XCTAssertEqual(
            RealtimeCadence.resolve(showPower: true, showNetworkSpeed: false, isDisplayActive: true),
            RealtimeCadence(interval: 2.0, tolerance: 0.4, powerSampleStride: 1)
        )
        XCTAssertEqual(
            RealtimeCadence.resolve(showPower: false, showNetworkSpeed: true, isDisplayActive: true),
            RealtimeCadence(interval: 1.0, tolerance: 0.2, powerSampleStride: 2)
        )
        XCTAssertEqual(
            RealtimeCadence.resolve(showPower: true, showNetworkSpeed: true, isDisplayActive: true),
            RealtimeCadence(interval: 1.0, tolerance: 0.2, powerSampleStride: 2)
        )
    }

    func testNetworkRateCalculator() {
        XCTAssertEqual(NetworkRateCalculator.counterDelta(current: 1_500, previous: 500), 1_000)
        XCTAssertEqual(NetworkRateCalculator.counterDelta(current: 500, previous: 500), 0)

        let modulus = UInt64(UInt32.max) + 1
        XCTAssertEqual(
            NetworkRateCalculator.counterDelta(current: 100, previous: modulus - 400),
            500
        )
        XCTAssertNil(
            NetworkRateCalculator.counterDelta(current: 100, previous: modulus + 10)
        )

        XCTAssertEqual(
            NetworkRateCalculator.bytesPerSecond(current: 3_000, previous: 1_000, elapsed: 2.0) ?? -1,
            1_000,
            accuracy: 0.001
        )
        XCTAssertNil(
            NetworkRateCalculator.bytesPerSecond(current: 3_000, previous: 1_000, elapsed: 0)
        )
        XCTAssertNil(
            NetworkRateCalculator.bytesPerSecond(current: 3_000, previous: 1_000, elapsed: -1)
        )
    }

    func testSMCReadRetryPolicy() {
        XCTAssertFalse(SMCReadRetryPolicy.shouldReconnect(for: .success))
        XCTAssertFalse(SMCReadRetryPolicy.shouldReconnect(for: .transientMismatch))
        XCTAssertFalse(SMCReadRetryPolicy.shouldReconnect(for: .unsupported))
        XCTAssertTrue(SMCReadRetryPolicy.shouldReconnect(for: .connectionError))

        XCTAssertTrue(SMCReadRetryPolicy.canAttemptOpen(now: 10, lastFailedOpenAt: nil))
        XCTAssertFalse(SMCReadRetryPolicy.canAttemptOpen(now: 100, lastFailedOpenAt: 50, backoffInterval: 60))
        XCTAssertTrue(SMCReadRetryPolicy.canAttemptOpen(now: 110, lastFailedOpenAt: 50, backoffInterval: 60))
    }
}

import XCTest
@testable import MacTool

final class BatteryReaderTests: XCTestCase {
    func testReadsMacOS27NestedBatteryLayout() throws {
        let batteryProperties: [String: Any] = [
            "CurrentCapacity": 79,
            "Voltage": 12_563,
            "InstantAmperage": 524,
            "ExternalConnected": true,
            "IsCharging": true,
            "FullyCharged": false,
            "CycleCount": 62,
            "BatteryData": [
                "DesignCapacity": 4_629,
                "FullChargeCapacity": 4_461,
                "RemainingCapacity": 3_408
            ],
            "PowerTelemetryData": [
                "SystemPowerIn": 28_400,
                "SystemLoad": 23_385,
                "BatteryPower": 5_015
            ]
        ]
        let packProperties: [String: Any] = [
            "BatteryData": [
                "StateOfCharge": 76,
                "AppleRawCurrentCapacity": 3_408,
                "AppleRawMaxCapacity": 4_461,
                "DesignCapacity": 4_629,
                "CycleCount": 62
            ]
        ]

        let snapshot = BatteryReader.snapshot(
            batteryProperties: batteryProperties,
            packProperties: packProperties
        )

        XCTAssertEqual(snapshot.systemPercent, 79)
        XCTAssertEqual(snapshot.rawPercent, 76)
        XCTAssertEqual(snapshot.designCapacityMAh, 4_629)
        XCTAssertEqual(snapshot.fullChargeCapacityMAh, 4_461)
        XCTAssertEqual(snapshot.remainingCapacityMAh, 3_408)
        XCTAssertEqual(snapshot.voltageMillivolts, 12_563)
        XCTAssertEqual(snapshot.currentMilliamps, 524)
        XCTAssertEqual(snapshot.cycleCount, 62)
        let powerSample = try XCTUnwrap(snapshot.adapterPowerSample)
        XCTAssertEqual(powerSample.inputWatts, 28.4, accuracy: 0.001)
        XCTAssertEqual(powerSample.systemWatts, 23.385, accuracy: 0.001)
        XCTAssertEqual(powerSample.batteryWatts, 5.015, accuracy: 0.001)
    }

    func testReadsLegacyTopLevelBatteryLayout() {
        let batteryProperties: [String: Any] = [
            "CurrentCapacity": 80,
            "AppleRawCurrentCapacity": 4_000,
            "AppleRawMaxCapacity": 5_000,
            "DesignCapacity": 5_200,
            "Voltage": 12_000,
            "InstantAmperage": UInt32.max - 999,
            "ExternalConnected": false,
            "CycleCount": 100
        ]

        let snapshot = BatteryReader.snapshot(
            batteryProperties: batteryProperties,
            packProperties: nil
        )

        XCTAssertEqual(snapshot.systemPercent, 80)
        XCTAssertEqual(snapshot.rawPercent, 80)
        XCTAssertEqual(snapshot.designCapacityMAh, 5_200)
        XCTAssertEqual(snapshot.fullChargeCapacityMAh, 5_000)
        XCTAssertEqual(snapshot.remainingCapacityMAh, 4_000)
        XCTAssertEqual(snapshot.currentMilliamps, -1_000)
        XCTAssertEqual(snapshot.externalConnected, false)
        XCTAssertEqual(snapshot.cycleCount, 100)
    }

    func testFallsBackToCalculatedRawPercentage() {
        let snapshot = BatteryReader.snapshot(
            batteryProperties: [
                "CurrentCapacity": 82,
                "BatteryData": [
                    "DesignCapacity": 5_000,
                    "FullChargeCapacity": 4_500,
                    "RemainingCapacity": 3_600
                ]
            ],
            packProperties: nil
        )

        XCTAssertEqual(snapshot.rawPercent, 80)
    }
}

import Foundation

@main
enum CompatibilityTestRunner {
    static func main() {
        testMacOS27Layout()
        testLegacyLayout()
        print("Compatibility tests passed")
    }

    private static func testMacOS27Layout() {
        let snapshot = BatteryReader.snapshot(
            batteryProperties: [
                "CurrentCapacity": 79,
                "Voltage": 12_563,
                "InstantAmperage": 524,
                "ExternalConnected": true,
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
            ],
            packProperties: [
                "BatteryData": [
                    "StateOfCharge": 76,
                    "AppleRawCurrentCapacity": 3_408,
                    "AppleRawMaxCapacity": 4_461,
                    "DesignCapacity": 4_629
                ]
            ]
        )

        require(snapshot.systemPercent == 79, "macOS 27 system percentage")
        require(snapshot.rawPercent == 76, "macOS 27 raw percentage")
        require(snapshot.designCapacityMAh == 4_629, "macOS 27 design capacity")
        require(snapshot.fullChargeCapacityMAh == 4_461, "macOS 27 full capacity")
        require(snapshot.remainingCapacityMAh == 3_408, "macOS 27 remaining capacity")
        require(snapshot.cycleCount == 62, "macOS 27 cycle count")
        require(
            snapshot.adapterPowerSample.map { abs($0.batteryWatts - 5.015) < 0.001 } == true,
            "macOS 27 power telemetry"
        )
    }

    private static func testLegacyLayout() {
        let snapshot = BatteryReader.snapshot(
            batteryProperties: [
                "CurrentCapacity": 80,
                "AppleRawCurrentCapacity": 4_000,
                "AppleRawMaxCapacity": 5_000,
                "DesignCapacity": 5_200,
                "InstantAmperage": UInt32.max - 999,
                "CycleCount": 100
            ],
            packProperties: nil
        )

        require(snapshot.rawPercent == 80, "legacy raw percentage")
        require(snapshot.designCapacityMAh == 5_200, "legacy design capacity")
        require(snapshot.fullChargeCapacityMAh == 5_000, "legacy full capacity")
        require(snapshot.remainingCapacityMAh == 4_000, "legacy remaining capacity")
        require(snapshot.currentMilliamps == -1_000, "legacy signed current")
        require(snapshot.cycleCount == 100, "legacy cycle count")
    }

    private static func require(
        _ condition: @autoclosure () -> Bool,
        _ description: String
    ) {
        guard condition() else {
            fputs("Compatibility test failed: \(description)\n", stderr)
            exit(1)
        }
    }
}

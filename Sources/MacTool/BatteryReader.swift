import Foundation
import IOKit

struct BatterySnapshot {
    struct AdapterPowerSample {
        let inputWatts: Double
        let systemWatts: Double

        var batteryWatts: Double {
            inputWatts - systemWatts
        }
    }

    let systemPercent: Int?
    let rawPercent: Int?
    let designCapacityMAh: Int?
    let fullChargeCapacityMAh: Int?
    let remainingCapacityMAh: Int?
    let voltageMillivolts: Double?
    let currentMilliamps: Double?
    let externalConnected: Bool?
    let isCharging: Bool
    let fullyCharged: Bool
    let cycleCount: Int?
    let adapterPowerSample: AdapterPowerSample?
}

struct BatteryPowerStatus {
    let externalConnected: Bool?
    let isCharging: Bool
    let fullyCharged: Bool
    let systemPercent: Int?
    let voltageMillivolts: Double?
    let currentMilliamps: Double?
}

enum BatteryReader {
    static func readSnapshot() -> BatterySnapshot? {
        guard let batteryProperties = properties(for: "AppleSmartBattery") else {
            return nil
        }
        let packProperties = properties(for: "AppleSmartBatteryPack")
        return snapshot(
            batteryProperties: batteryProperties,
            packProperties: packProperties
        )
    }

    static func readExternalConnected() -> Bool? {
        withService(named: "AppleSmartBattery") { service in
            boolean(property("ExternalConnected", from: service))
        }
    }

    static func readPowerTelemetrySample() -> BatterySnapshot.AdapterPowerSample? {
        withService(named: "AppleSmartBattery") { service in
            adapterPowerSample(from: dictionary(property("PowerTelemetryData", from: service)))
        }
    }

    static func readPowerStatus() -> BatteryPowerStatus? {
        withService(named: "AppleSmartBattery") { service in
            let externalConnected = boolean(property("ExternalConnected", from: service))
            let topIsCharging = boolean(property("IsCharging", from: service))
            let topFullyCharged = boolean(property("FullyCharged", from: service))
            let topSystemPercent = integer(property("CurrentCapacity", from: service))
                .map(clampedPercent)
            let voltageMillivolts = positiveNumber(property("Voltage", from: service))
                ?? positiveNumber(property("AppleRawBatteryVoltage", from: service))
            let currentMilliamps = signedCurrent(property("InstantAmperage", from: service))
                ?? signedCurrent(property("Amperage", from: service))

            let needsBatteryData = topIsCharging == nil
                || topFullyCharged == nil
                || topSystemPercent == nil
            let batteryData = needsBatteryData
                ? dictionary(property("BatteryData", from: service))
                : nil

            return BatteryPowerStatus(
                externalConnected: externalConnected,
                isCharging: topIsCharging
                    ?? boolean(batteryData?["IsCharging"])
                    ?? false,
                fullyCharged: topFullyCharged
                    ?? boolean(batteryData?["FullyCharged"])
                    ?? false,
                systemPercent: topSystemPercent
                    ?? integer(batteryData?["CurrentCapacity"]).map(clampedPercent),
                voltageMillivolts: voltageMillivolts,
                currentMilliamps: currentMilliamps
            )
        }
    }

    static func snapshot(
        batteryProperties: [String: Any],
        packProperties: [String: Any]?
    ) -> BatterySnapshot {
        let batteryData = dictionary(batteryProperties["BatteryData"])
        let packData = dictionary(packProperties?["BatteryData"])

        let systemPercent = integer(
            batteryProperties["CurrentCapacity"],
            batteryData?["CurrentCapacity"],
            packData?["CurrentCapacity"]
        ).map(clampedPercent)

        let rawCurrent = integer(
            batteryProperties["AppleRawCurrentCapacity"],
            packData?["AppleRawCurrentCapacity"],
            batteryData?["RemainingCapacity"]
        )
        let rawMaximum = integer(
            batteryProperties["AppleRawMaxCapacity"],
            packData?["AppleRawMaxCapacity"],
            batteryData?["FullChargeCapacity"]
        )
        let calculatedRawPercent: Int?
        if let rawCurrent, let rawMaximum, rawMaximum > 0 {
            calculatedRawPercent = Int(
                (Double(rawCurrent) / Double(rawMaximum) * 100).rounded()
            )
        } else {
            calculatedRawPercent = nil
        }
        let rawPercent = integer(
            packData?["StateOfCharge"],
            batteryData?["StateOfCharge"]
        ).map(clampedPercent)
            ?? calculatedRawPercent.map(clampedPercent)
            ?? systemPercent

        let telemetry = dictionary(batteryProperties["PowerTelemetryData"])

        return BatterySnapshot(
            systemPercent: systemPercent,
            rawPercent: rawPercent,
            designCapacityMAh: positiveInteger(
                batteryProperties["DesignCapacity"],
                packData?["DesignCapacity"],
                batteryData?["DesignCapacity"]
            ),
            fullChargeCapacityMAh: positiveInteger(
                batteryProperties["AppleRawMaxCapacity"],
                packData?["AppleRawMaxCapacity"],
                batteryData?["FullChargeCapacity"]
            ),
            remainingCapacityMAh: nonnegativeInteger(
                batteryProperties["AppleRawCurrentCapacity"],
                packData?["AppleRawCurrentCapacity"],
                batteryData?["RemainingCapacity"]
            ),
            voltageMillivolts: positiveNumber(
                batteryProperties["Voltage"],
                batteryProperties["AppleRawBatteryVoltage"],
                packData?["Voltage"],
                packData?["AppleRawBatteryVoltage"]
            ),
            currentMilliamps: signedCurrent(
                batteryProperties["InstantAmperage"],
                batteryProperties["Amperage"],
                packData?["InstantAmperage"],
                packData?["Amperage"]
            ),
            externalConnected: boolean(batteryProperties["ExternalConnected"]),
            isCharging: boolean(batteryProperties["IsCharging"])
                ?? boolean(batteryData?["IsCharging"])
                ?? false,
            fullyCharged: boolean(batteryProperties["FullyCharged"])
                ?? boolean(batteryData?["FullyCharged"])
                ?? false,
            cycleCount: nonnegativeInteger(
                batteryProperties["CycleCount"],
                packData?["CycleCount"],
                batteryData?["CycleCount"]
            ),
            adapterPowerSample: adapterPowerSample(from: telemetry)
        )
    }

    private static func withService<T>(
        named serviceClass: String,
        _ body: (io_service_t) -> T?
    ) -> T? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching(serviceClass)
        )
        guard service != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(service) }
        return body(service)
    }

    private static func property(_ key: String, from service: io_service_t) -> Any? {
        IORegistryEntryCreateCFProperty(
            service,
            key as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue()
    }

    private static func properties(for serviceClass: String) -> [String: Any]? {
        withService(named: serviceClass) { service in
            var unmanagedProperties: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(
                service,
                &unmanagedProperties,
                kCFAllocatorDefault,
                0
            ) == KERN_SUCCESS else {
                return nil
            }
            return unmanagedProperties?.takeRetainedValue() as? [String: Any]
        }
    }

    private static func adapterPowerSample(
        from telemetry: [String: Any]?
    ) -> BatterySnapshot.AdapterPowerSample? {
        guard let telemetry else {
            return nil
        }

        let inputWatts = milliwatts(telemetry["SystemPowerIn"])
        let systemWatts = milliwatts(telemetry["SystemLoad"])
        let batteryWatts = milliwatts(telemetry["BatteryPower"])

        let resolvedInput: Double?
        let resolvedSystem: Double?
        if let inputWatts, let systemWatts {
            resolvedInput = inputWatts
            resolvedSystem = systemWatts
        } else if let systemWatts, let batteryWatts {
            resolvedInput = systemWatts + batteryWatts
            resolvedSystem = systemWatts
        } else if let inputWatts, let batteryWatts {
            resolvedInput = inputWatts
            resolvedSystem = inputWatts - batteryWatts
        } else {
            return nil
        }

        guard let resolvedInput, let resolvedSystem,
              resolvedInput >= 0, resolvedInput < 300,
              resolvedSystem >= 0, resolvedSystem < 300,
              abs(resolvedInput - resolvedSystem) < 300
        else {
            return nil
        }
        return BatterySnapshot.AdapterPowerSample(
            inputWatts: resolvedInput,
            systemWatts: resolvedSystem
        )
    }

    private static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private static func integer(_ values: Any?...) -> Int? {
        values.lazy.compactMap { ($0 as? NSNumber)?.intValue }.first
    }

    private static func positiveInteger(_ values: Any?...) -> Int? {
        values.lazy
            .compactMap { ($0 as? NSNumber)?.intValue }
            .first { $0 > 0 }
    }

    private static func nonnegativeInteger(_ values: Any?...) -> Int? {
        values.lazy
            .compactMap { ($0 as? NSNumber)?.intValue }
            .first { $0 >= 0 }
    }

    private static func positiveNumber(_ values: Any?...) -> Double? {
        values.lazy
            .compactMap { ($0 as? NSNumber)?.doubleValue }
            .first { $0 > 0 }
    }

    private static func boolean(_ value: Any?) -> Bool? {
        (value as? NSNumber)?.boolValue
    }

    private static func signedCurrent(_ values: Any?...) -> Double? {
        guard let rawValue = values.lazy
            .compactMap({ ($0 as? NSNumber)?.int64Value })
            .first
        else {
            return nil
        }
        if rawValue > Int64(Int32.max), rawValue <= Int64(UInt32.max) {
            return Double(rawValue - (Int64(UInt32.max) + 1))
        }
        return Double(rawValue)
    }

    private static func milliwatts(_ value: Any?) -> Double? {
        guard let raw = (value as? NSNumber)?.doubleValue,
              raw.isFinite, raw >= 0, raw < 300_000
        else {
            return nil
        }
        return raw / 1_000
    }

    private static func clampedPercent(_ value: Int) -> Int {
        min(100, max(0, value))
    }
}

import Foundation
import IOKit

// The AppleSMC user-client layout follows the MIT-licensed implementation in
// Stats by Serhiy Mytrovtsiy: https://github.com/exelban/stats
@MainActor
final class SMCPowerReader {
    struct AdapterPowerSample {
        let inputWatts: Double
        let systemWatts: Double

        var batteryWatts: Double {
            inputWatts - systemWatts
        }
    }

    enum AdapterSampleOutcome {
        case sample(AdapterPowerSample)
        case transientMismatch
        case unavailable
    }

    private enum KeyCode {
        static let ppbr: UInt32 = 0x5050_4252 // "PPBR"
        static let pdtr: UInt32 = 0x5044_5452 // "PDTR"
        static let pstr: UInt32 = 0x5053_5452 // "PSTR"
    }

    private enum DataTypeCode {
        static let flt: UInt32 = 0x666C_7420 // "flt "
        static let ui8: UInt32 = 0x7569_3820 // "ui8 "
        static let ui16: UInt32 = 0x7569_3136 // "ui16"
        static let ui32: UInt32 = 0x7569_3332 // "ui32"
    }

    private enum KeyInfoOutcome {
        case info(KeyInfo)
        case unsupported
        case ioError
    }

    private enum KeyReadOutcome {
        case value(Double)
        case unsupported
        case ioError
    }

    private enum Command: UInt8 {
        case readBytes = 5
        case readKeyInfo = 9
    }

    private struct Version {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct PowerLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private typealias Bytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    private struct KeyData {
        var key: UInt32 = 0
        var version = Version()
        var powerLimit = PowerLimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private let kernelIndex: UInt32 = 2
    private var connection: io_connect_t = 0
    private var keyInfoCache: [UInt32: KeyInfo] = [:]
    private var unsupportedKeys: Set<UInt32> = []
    private var lastFailedOpenUptime: TimeInterval?

    var isAvailable: Bool {
        connection != 0
    }

    init() {
        openConnection()
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    func resetConnectionAfterWake() {
        closeConnection()
        unsupportedKeys.removeAll(keepingCapacity: true)
        lastFailedOpenUptime = nil
        openConnection()
    }

    func readDischargingWatts() -> Double? {
        readWithReconnect { self.validatedDischargingWatts() }
    }

    func readAdapterPowerSampleOutcome() -> AdapterSampleOutcome {
        readWithReconnect { self.validatedAdapterPowerSample() }
    }

    func readAdapterPowerSample() -> AdapterPowerSample? {
        switch readAdapterPowerSampleOutcome() {
        case .sample(let sample):
            return sample
        case .transientMismatch, .unavailable:
            return nil
        }
    }

    func readAdapterWatts() -> Double? {
        readWithReconnect { self.validatedAdapterWatts() }
    }

    func readSystemWatts() -> Double? {
        readWithReconnect { self.validatedSystemWatts() }
    }

    private func readWithReconnect<T>(_ read: () -> (value: T, status: SMCReadStatus)) -> T {
        let first = read()
        guard SMCReadRetryPolicy.shouldReconnect(for: first.status) else {
            return first.value
        }

        // The AppleSMC user client can become stale after sleep/wake.
        closeConnection()
        openConnection()
        guard connection != 0 else {
            return first.value
        }
        return read().value
    }

    private func openConnection() {
        guard connection == 0 else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard SMCReadRetryPolicy.canAttemptOpen(
            now: now,
            lastFailedOpenAt: lastFailedOpenUptime
        ) else {
            return
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else {
            lastFailedOpenUptime = now
            return
        }
        defer { IOObjectRelease(service) }

        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            connection = 0
            lastFailedOpenUptime = now
            return
        }
        lastFailedOpenUptime = nil
    }

    private func closeConnection() {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
        keyInfoCache.removeAll(keepingCapacity: true)
    }

    private func validatedDischargingWatts() -> (value: Double?, status: SMCReadStatus) {
        switch readValue(keyCode: KeyCode.ppbr) {
        case .value(let batteryPower):
            guard batteryPower.isFinite else {
                return (nil, .transientMismatch)
            }
            let watts = abs(batteryPower)
            return watts < 300 ? (watts, .success) : (nil, .transientMismatch)
        case .unsupported:
            return (nil, .unsupported)
        case .ioError:
            return (nil, .connectionError)
        }
    }

    private func validatedAdapterPowerSample() -> (value: AdapterSampleOutcome, status: SMCReadStatus) {
        // SMC keys are read sequentially, not as an atomic snapshot. Read both
        // twice and reject a sample if either side changed during the read; this
        // avoids briefly showing adapter input as battery charging power.
        let r1 = readFiniteValue(KeyCode.pdtr)
        guard let adapterPower1 = r1.value else {
            return (r1.status == .transientMismatch ? .transientMismatch : .unavailable, r1.status)
        }
        let r2 = readFiniteValue(KeyCode.pstr)
        guard let systemPower1 = r2.value else {
            return (r2.status == .transientMismatch ? .transientMismatch : .unavailable, r2.status)
        }
        let r3 = readFiniteValue(KeyCode.pdtr)
        guard let adapterPower2 = r3.value else {
            return (r3.status == .transientMismatch ? .transientMismatch : .unavailable, r3.status)
        }
        let r4 = readFiniteValue(KeyCode.pstr)
        guard let systemPower2 = r4.value else {
            return (r4.status == .transientMismatch ? .transientMismatch : .unavailable, r4.status)
        }
        guard abs(adapterPower2 - adapterPower1) <= 3,
              abs(systemPower2 - systemPower1) <= 3
        else {
            return (.transientMismatch, .transientMismatch)
        }
        let adapterPower = (adapterPower1 + adapterPower2) / 2
        let systemPower = (systemPower1 + systemPower2) / 2
        guard adapterPower >= 0, adapterPower < 300,
              systemPower >= 0, systemPower < 300,
              abs(adapterPower - systemPower) < 300
        else {
            return (.transientMismatch, .transientMismatch)
        }
        return (.sample(AdapterPowerSample(inputWatts: adapterPower, systemWatts: systemPower)), .success)
    }

    private func readFiniteValue(_ keyCode: UInt32) -> (value: Double?, status: SMCReadStatus) {
        switch readValue(keyCode: keyCode) {
        case .value(let value):
            guard value.isFinite else {
                return (nil, .transientMismatch)
            }
            return (value, .success)
        case .unsupported:
            return (nil, .unsupported)
        case .ioError:
            return (nil, .connectionError)
        }
    }

    private func validatedAdapterWatts() -> (value: Double?, status: SMCReadStatus) {
        // PDTR is adapter input power. PSTR keeps the display useful on machines
        // where adapter input is unavailable, but excludes charging overhead.
        validatedFirstWatts(keys: [KeyCode.pdtr, KeyCode.pstr])
    }

    private func validatedSystemWatts() -> (value: Double?, status: SMCReadStatus) {
        validatedFirstWatts(keys: [KeyCode.pstr, KeyCode.pdtr])
    }

    private func validatedFirstWatts(keys: [UInt32]) -> (value: Double?, status: SMCReadStatus) {
        var sawTransient = false
        for keyCode in keys {
            switch readValue(keyCode: keyCode) {
            case .value(let power):
                guard power.isFinite else {
                    sawTransient = true
                    continue
                }
                let watts = max(0, power)
                if watts < 300 {
                    return (watts, .success)
                }
                sawTransient = true
            case .unsupported:
                continue
            case .ioError:
                return (nil, .connectionError)
            }
        }
        return (nil, sawTransient ? .transientMismatch : .unsupported)
    }

    private func readValue(keyCode: UInt32) -> KeyReadOutcome {
        guard connection != 0 else {
            return .ioError
        }

        let keyInfo: KeyInfo
        switch readKeyInfo(keyCode) {
        case .info(let info):
            keyInfo = info
        case .unsupported:
            return .unsupported
        case .ioError:
            return .ioError
        }

        var input = KeyData()
        var output = KeyData()
        input.key = keyCode
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = Command.readBytes.rawValue

        guard call(input: &input, output: &output) == kIOReturnSuccess else {
            return .ioError
        }
        guard output.result == 0 else {
            unsupportedKeys.insert(keyCode)
            return .unsupported
        }

        return withUnsafeBytes(of: output.bytes) { raw -> KeyReadOutcome in
            switch keyInfo.dataType {
            case DataTypeCode.flt:
                guard raw.count >= 4 else {
                    unsupportedKeys.insert(keyCode)
                    return .unsupported
                }
                let bits = UInt32(raw[0])
                    | UInt32(raw[1]) << 8
                    | UInt32(raw[2]) << 16
                    | UInt32(raw[3]) << 24
                return .value(Double(Float(bitPattern: bits)))
            case DataTypeCode.ui8:
                guard raw.count >= 1 else {
                    unsupportedKeys.insert(keyCode)
                    return .unsupported
                }
                return .value(Double(raw[0]))
            case DataTypeCode.ui16:
                guard raw.count >= 2 else {
                    unsupportedKeys.insert(keyCode)
                    return .unsupported
                }
                return .value(Double(UInt16(raw[0]) << 8 | UInt16(raw[1])))
            case DataTypeCode.ui32:
                guard raw.count >= 4 else {
                    unsupportedKeys.insert(keyCode)
                    return .unsupported
                }
                return .value(Double(
                    UInt32(raw[0]) << 24
                        | UInt32(raw[1]) << 16
                        | UInt32(raw[2]) << 8
                        | UInt32(raw[3])
                ))
            default:
                unsupportedKeys.insert(keyCode)
                return .unsupported
            }
        }
    }

    private func readKeyInfo(_ key: UInt32) -> KeyInfoOutcome {
        if unsupportedKeys.contains(key) {
            return .unsupported
        }
        if let cached = keyInfoCache[key] {
            return .info(cached)
        }
        guard connection != 0 else {
            return .ioError
        }

        var input = KeyData()
        var output = KeyData()
        input.key = key
        input.data8 = Command.readKeyInfo.rawValue

        guard call(input: &input, output: &output) == kIOReturnSuccess else {
            return .ioError
        }
        guard output.result == 0,
              output.keyInfo.dataSize > 0,
              output.keyInfo.dataSize <= 32
        else {
            unsupportedKeys.insert(key)
            return .unsupported
        }

        keyInfoCache[key] = output.keyInfo
        return .info(output.keyInfo)
    }

    private func call(input: inout KeyData, output: inout KeyData) -> kern_return_t {
        let inputSize = MemoryLayout<KeyData>.stride
        var outputSize = MemoryLayout<KeyData>.stride
        return IOConnectCallStructMethod(
            connection,
            kernelIndex,
            &input,
            inputSize,
            &output,
            &outputSize
        )
    }
}

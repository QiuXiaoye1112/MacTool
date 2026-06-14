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

    init() {
        openConnection()
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    func readDischargingWatts() -> Double? {
        readWithReconnect { self.validatedDischargingWatts() }
    }

    func readAdapterPowerSample() -> AdapterPowerSample? {
        readWithReconnect { self.validatedAdapterPowerSample() }
    }

    func readAdapterWatts() -> Double? {
        readWithReconnect { self.validatedAdapterWatts() }
    }

    func readSystemWatts() -> Double? {
        readWithReconnect { self.validatedSystemWatts() }
    }

    private func readWithReconnect<T>(_ read: () -> T?) -> T? {
        if let value = read() {
            return value
        }

        // The AppleSMC user client can become stale after sleep/wake.
        closeConnection()
        openConnection()
        return read()
    }

    private func openConnection() {
        guard connection == 0 else {
            return
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else {
            return
        }
        defer { IOObjectRelease(service) }

        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            connection = 0
            return
        }
    }

    private func closeConnection() {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
        keyInfoCache.removeAll(keepingCapacity: true)
    }

    private func validatedDischargingWatts() -> Double? {
        guard let batteryPower = readValue(key: "PPBR"), batteryPower.isFinite else {
            return nil
        }
        let watts = abs(batteryPower)
        return watts < 300 ? watts : nil
    }

    private func validatedAdapterPowerSample() -> AdapterPowerSample? {
        // SMC keys are read sequentially, not as an atomic snapshot. Read both
        // twice and reject a sample if either side changed during the read; this
        // avoids briefly showing adapter input as battery charging power.
        guard let adapterPower1 = readValue(key: "PDTR"), adapterPower1.isFinite,
              let systemPower1 = readValue(key: "PSTR"), systemPower1.isFinite,
              let adapterPower2 = readValue(key: "PDTR"), adapterPower2.isFinite,
              let systemPower2 = readValue(key: "PSTR"), systemPower2.isFinite
        else {
            return nil
        }
        guard abs(adapterPower2 - adapterPower1) <= 3,
              abs(systemPower2 - systemPower1) <= 3
        else {
            return nil
        }
        let adapterPower = (adapterPower1 + adapterPower2) / 2
        let systemPower = (systemPower1 + systemPower2) / 2
        guard adapterPower >= 0, adapterPower < 300,
              systemPower >= 0, systemPower < 300,
              abs(adapterPower - systemPower) < 300
        else {
            return nil
        }
        return AdapterPowerSample(inputWatts: adapterPower, systemWatts: systemPower)
    }

    private func validatedAdapterWatts() -> Double? {
        // PDTR is adapter input power. PSTR keeps the display useful on machines
        // where adapter input is unavailable, but excludes charging overhead.
        for key in ["PDTR", "PSTR"] {
            guard let power = readValue(key: key), power.isFinite else {
                continue
            }
            let watts = max(0, power)
            if watts < 300 {
                return watts
            }
        }
        return nil
    }

    private func validatedSystemWatts() -> Double? {
        for key in ["PSTR", "PDTR"] {
            guard let power = readValue(key: key), power.isFinite else {
                continue
            }
            let watts = max(0, power)
            if watts < 300 {
                return watts
            }
        }
        return nil
    }

    private func readValue(key: String) -> Double? {
        guard connection != 0, let keyCode = fourCharacterCode(key) else {
            return nil
        }

        guard let keyInfo = readKeyInfo(keyCode), keyInfo.dataSize > 0, keyInfo.dataSize <= 32 else {
            return nil
        }

        var input = KeyData()
        var output = KeyData()
        input.key = keyCode
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = Command.readBytes.rawValue

        guard call(input: &input, output: &output) == kIOReturnSuccess, output.result == 0 else {
            return nil
        }

        let bytes = byteArray(output.bytes)
        switch fourCharacterString(keyInfo.dataType) {
        case "flt ":
            let bits = UInt32(bytes[0])
                | UInt32(bytes[1]) << 8
                | UInt32(bytes[2]) << 16
                | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case "ui8 ":
            return Double(bytes[0])
        case "ui16":
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32":
            return Double(
                UInt32(bytes[0]) << 24
                    | UInt32(bytes[1]) << 16
                    | UInt32(bytes[2]) << 8
                    | UInt32(bytes[3])
            )
        default:
            return nil
        }
    }

    private func readKeyInfo(_ key: UInt32) -> KeyInfo? {
        if let cached = keyInfoCache[key] {
            return cached
        }

        var input = KeyData()
        var output = KeyData()
        input.key = key
        input.data8 = Command.readKeyInfo.rawValue

        guard call(input: &input, output: &output) == kIOReturnSuccess, output.result == 0 else {
            return nil
        }

        keyInfoCache[key] = output.keyInfo
        return output.keyInfo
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

    private func fourCharacterCode(_ string: String) -> UInt32? {
        let bytes = Array(string.utf8)
        guard bytes.count == 4 else {
            return nil
        }
        return bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func fourCharacterString(_ code: UInt32) -> String {
        String(bytes: [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff)
        ], encoding: .ascii) ?? ""
    }

    private func byteArray(_ bytes: Bytes) -> [UInt8] {
        withUnsafeBytes(of: bytes) { Array($0) }
    }
}

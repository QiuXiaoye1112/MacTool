import Foundation

struct StatusBarLayoutKey: Equatable, Sendable {
    let showsIcon: Bool
    let showsPower: Bool
    let showsNetwork: Bool
}

struct StatusBarRenderState: Equatable, Sendable {
    let powerText: String?
    let downloadText: String?
    let uploadText: String?
    let symbolName: String?

    var layoutKey: StatusBarLayoutKey {
        StatusBarLayoutKey(
            showsIcon: symbolName != nil,
            showsPower: powerText != nil,
            showsNetwork: downloadText != nil && uploadText != nil
        )
    }
}

struct RealtimeCadence: Equatable, Sendable {
    let interval: TimeInterval
    let tolerance: TimeInterval
    let powerSampleStride: Int

    static func resolve(
        showPower: Bool,
        showNetworkSpeed: Bool,
        isDisplayActive: Bool
    ) -> RealtimeCadence? {
        guard isDisplayActive, showPower || showNetworkSpeed else {
            return nil
        }

        if showNetworkSpeed {
            // Keep network speed responsive at 1s with 20% coalescing tolerance,
            // while sampling power every other tick (2s) in steady state.
            return RealtimeCadence(
                interval: 1.0,
                tolerance: 0.2,
                powerSampleStride: 2
            )
        }

        // Power values change more slowly; 2s interval with 20% tolerance halves wakeups.
        return RealtimeCadence(
            interval: 2.0,
            tolerance: 0.4,
            powerSampleStride: 1
        )
    }
}

enum NetworkRateCalculator {
    static func counterDelta(current: UInt64, previous: UInt64) -> UInt64? {
        if current >= previous {
            return current - previous
        }

        // getifaddrs exposes 32-bit counters on macOS. Busy interfaces wrap at
        // 4 GiB, which previously made the speed disappear for one sample.
        let modulus = UInt64(UInt32.max) + 1
        guard current < modulus, previous < modulus else {
            return nil
        }
        return current + modulus - previous
    }

    static func bytesPerSecond(
        current: UInt64,
        previous: UInt64,
        elapsed: TimeInterval
    ) -> Double? {
        guard elapsed > 0, let delta = counterDelta(current: current, previous: previous) else {
            return nil
        }
        return Double(delta) / elapsed
    }
}

enum SMCReadStatus: Equatable, Sendable {
    case success
    case transientMismatch
    case unsupported
    case connectionError
}

enum SMCReadRetryPolicy {
    static let defaultReconnectBackoff: TimeInterval = 60

    static func shouldReconnect(for status: SMCReadStatus) -> Bool {
        status == .connectionError
    }

    static func canAttemptOpen(
        now: TimeInterval,
        lastFailedOpenAt: TimeInterval?,
        backoffInterval: TimeInterval = defaultReconnectBackoff
    ) -> Bool {
        guard let lastFailedOpenAt else {
            return true
        }
        return (now - lastFailedOpenAt) >= backoffInterval
    }
}

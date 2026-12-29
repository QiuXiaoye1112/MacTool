import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration
import Darwin

@MainActor
private final class PassthroughStackView: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

@MainActor
final class MacToolApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Tuning {
        static let refreshInterval: TimeInterval = 60
        static let refreshTolerance: TimeInterval = 5
        static let pluggedStatusRefreshInterval: TimeInterval = 15
        static let saveInterval: TimeInterval = 60
        static let statusIconWidth: CGFloat = 15
        static let statusNetworkWidth: CGFloat = 24
        static let statusSpacing: CGFloat = 3
        static let statusMetricSpacing: CGFloat = 4
        static let statusHorizontalPadding: CGFloat = 4
        static let networkElapsedCap: TimeInterval = 5
    }

    private struct PowerReading {
        let watts: Double
        let batteryWatts: Double?
        let source: PowerSource
        let flow: PowerFlow
        let chargeLimitPercent: Int?
    }

    private struct BatteryLevelReading {
        let rawPercent: Int
    }

    private enum PowerSource: Equatable {
        case battery
        case powerAdapter
    }

    private enum PowerFlow: Equatable {
        case charging
        case discharging
        case adapter
        case chargeLimited
    }

    private struct NetworkCounters {
        let interface: String
        let receivedBytes: UInt64
        let sentBytes: UInt64
    }

    private struct NetworkSpeed {
        let downloadBytesPerSecond: Double
        let uploadBytesPerSecond: Double
    }

    private enum DefaultsKey {
        static let onBattery = "onBattery"
        static let adapterConnected = "adapterConnected"
        static let unpluggedAt = "unpluggedAt"
        static let pluggedAt = "pluggedAt"
        static let screenOnSeconds = "screenOnSeconds"
        static let chargingSeconds = "chargingSeconds"
        static let showPower = "showPower"
        static let showNetworkSpeed = "showNetworkSpeed"
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let statusIconView = NSImageView()
    private let statusPowerLabel = NSTextField(labelWithString: "")
    private let statusDownloadLabel = NSTextField(labelWithString: "")
    private let statusUploadLabel = NSTextField(labelWithString: "")
    private let statusNetworkStack = PassthroughStackView()
    private let statusContentStack = PassthroughStackView()
    private let smcPowerReader = SMCPowerReader()
    private var statusPowerSlotWidth: CGFloat = 0
    private var rotatedStatusIconCache: [String: NSImage] = [:]
    private var menuSymbolCache: [String: NSImage] = [:]
    private var lastStatusRenderState: StatusBarRenderState?
    private var lastStatusLayoutKey: StatusBarLayoutKey?
    private var lastToolTipPowerSource: PowerSource?
    private var networkStore: SCDynamicStore?
    private var networkStoreRunLoopSource: CFRunLoopSource?
    private var cachedPrimaryInterface: String?
    private var cachedPrimaryInterfaceCString: [CChar]?
    private var networkInterfaceNeedsRefresh = true
    private let timeItem = NSMenuItem(title: "Screen-on: 00:00", action: nil, keyEquivalent: "")
    private let chargingItem = NSMenuItem(title: "Plugged in: 00:00", action: nil, keyEquivalent: "")
    private let batteryLevelItem = NSMenuItem(title: "Battery: unavailable", action: nil, keyEquivalent: "")
    private lazy var batteryInfoItem: NSMenuItem = {
        let item = NSMenuItem(title: "电池信息", action: #selector(showBatteryInfo), keyEquivalent: "b")
        item.target = self
        item.image = menuSymbol("info.circle")
        return item
    }()
    private let powerItem = NSMenuItem(title: "Power: unavailable", action: nil, keyEquivalent: "")
    private let batteryPowerItem = NSMenuItem(title: "Battery Power: unavailable", action: nil, keyEquivalent: "")
    private let networkItem = NSMenuItem(title: "Network: unavailable", action: nil, keyEquivalent: "")
    private lazy var powerToggleItem: NSMenuItem = {
        let item = NSMenuItem(title: "Power", action: #selector(togglePowerDisplay), keyEquivalent: "p")
        item.target = self
        item.image = menuSymbol("bolt.fill")
        return item
    }()
    private lazy var networkToggleItem: NSMenuItem = {
        let item = NSMenuItem(title: "Network", action: #selector(toggleNetworkSpeedDisplay), keyEquivalent: "n")
        item.target = self
        item.image = menuSymbol("arrow.up.arrow.down")
        return item
    }()
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var refreshTimer: Timer?
    private var realtimeTimer: Timer?

    private var onBattery = false
    private var adapterConnected = false
    private var unpluggedAt: Date?
    private var pluggedAt: Date?
    private var screenOnSeconds: TimeInterval = 0
    private var chargingSeconds: TimeInterval = 0
    private var screenTickUptime: TimeInterval?
    private var lastSavedAt: Date?
    private var screenAwake = true
    private var systemAwake = true
    private var sessionActive = true
    private var countingScreenTime = false
    private var isMenuOpen = false
    private var realtimePowerSampleStride = 1
    private var realtimeTickCount = 0
    private var cachedBatteryPowerStatus: BatteryPowerStatus?
    private var cachedBatteryPowerStatusAt: Date?
    private var showPower = true
    private var currentPowerReading: PowerReading?
    private var powerWarmupSamplesRemaining = 0
    private var lastPowerAdapterConnected: Bool?
    private var stablePluggedPowerFlow: PowerFlow = .adapter
    private var pendingPluggedPowerFlow: PowerFlow?
    private var pendingPluggedPowerFlowCount = 0
    private var showNetworkSpeed = true
    private var previousNetworkCounters: NetworkCounters?
    private var previousNetworkSampleAt: Date?
    private var currentNetworkSpeed: NetworkSpeed?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        configureStatusButton()
        setStatusContent(power: "--W", download: "↓--", upload: "↑--", symbolName: nil)

        menu.addItem(timeItem)
        menu.addItem(chargingItem)
        menu.addItem(batteryLevelItem)
        menu.addItem(powerItem)
        menu.addItem(batteryPowerItem)
        menu.addItem(networkItem)
        timeItem.image = menuSymbol("display")
        chargingItem.image = menuSymbol("powerplug.fill")
        batteryLevelItem.image = menuSymbol("battery.100")
        powerItem.image = menuSymbol("bolt.fill")
        batteryPowerItem.image = menuSymbol("battery.100")
        networkItem.image = menuSymbol("arrow.up.arrow.down")
        menu.addItem(.separator())
        menu.addItem(powerToggleItem)
        menu.addItem(networkToggleItem)
        menu.addItem(batteryInfoItem)

        let resetItem = NSMenuItem(title: "Reset", action: #selector(resetCounter), keyEquivalent: "r")
        resetItem.target = self
        resetItem.image = menuSymbol("arrow.counterclockwise")
        menu.addItem(resetItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.image = menuSymbol("power")
        menu.addItem(quitItem)
        menu.delegate = self
        statusItem.menu = menu

        sessionActive = isSessionActive()
        registerWorkspaceNotifications()
        registerPowerSourceNotifications()
        registerNetworkConfigurationNotifications()
        restoreSavedState()

        powerWarmupSamplesRemaining = showPower ? 3 : 0
        update()
        updatePowerMonitoring()
        updateNetworkMonitoring()
        refreshPowerDisplay(now: Date())
    }

    func applicationWillTerminate(_ notification: Notification) {
        realtimeTimer?.invalidate()
        realtimeTimer = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        }
        if let source = networkStoreRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            networkStoreRunLoopSource = nil
        }
        if let store = networkStore {
            SCDynamicStoreSetNotificationKeys(store, nil, nil)
            networkStore = nil
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        updateScreenTimer()
        updateChargingTimer(at: Date())
        saveState()
    }

    @objc private func resetCounter() {
        let now = Date()
        unpluggedAt = onBattery ? now : nil
        pluggedAt = adapterConnected ? now : nil
        screenOnSeconds = 0
        chargingSeconds = 0
        countingScreenTime = shouldCountScreenTime
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        refreshMenu(now: now, forceSave: true)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    @objc private func togglePowerDisplay() {
        let now = Date()
        showPower.toggle()
        UserDefaults.standard.set(showPower, forKey: DefaultsKey.showPower)
        updatePowerMonitoring()
        refreshMenu(now: now, forceSave: true)
    }

    @objc private func toggleNetworkSpeedDisplay() {
        let now = Date()
        showNetworkSpeed.toggle()
        UserDefaults.standard.set(showNetworkSpeed, forKey: DefaultsKey.showNetworkSpeed)
        updateNetworkMonitoring()
        refreshPowerDisplay(now: now)
    }

    @objc private func updateRealtimeFromTimer() {
        let now = Date()
        realtimeTickCount &+= 1
        if showPower {
            let shouldSamplePower = realtimeTickCount % realtimePowerSampleStride == 0
                || powerWarmupSamplesRemaining > 0
                || pendingPluggedPowerFlow != nil
                || currentPowerReading == nil
            if shouldSamplePower {
                samplePowerReading(now: now)
            }
        }
        if showNetworkSpeed {
            sampleNetworkSpeed(at: now)
        }
        refreshPowerDisplay(now: now)
    }

    @objc private func updateFromTimer() {
        update()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        cachedBatteryPowerStatus = nil
        cachedBatteryPowerStatusAt = nil
        update()
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    private func registerWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionDidResignActive), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionDidBecomeActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        let distributedCenter = DistributedNotificationCenter.default()
        distributedCenter.addObserver(
            self,
            selector: #selector(screenDidLock),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        distributedCenter.addObserver(
            self,
            selector: #selector(screenDidUnlock),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    private func registerPowerSourceNotifications() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else {
                return
            }
            let app = Unmanaged<MacToolApp>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                app.handlePowerSourceNotification()
            }
        }, context)?.takeRetainedValue() else {
            return
        }

        powerSourceRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func registerNetworkConfigurationNotifications() {
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else {
                return
            }
            let app = Unmanaged<MacToolApp>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in
                app.handleNetworkConfigurationChange()
            }
        }
        guard let store = SCDynamicStoreCreate(nil, "MacTool" as CFString, callback, &context) else {
            return
        }
        let keys: [CFString] = [
            "State:/Network/Global/IPv4" as CFString,
            "State:/Network/Global/IPv6" as CFString,
            "Setup:/Network/Global/IPv4" as CFString
        ]
        let patterns: [CFString] = [
            "State:/Network/Service/[^/]+/IPv4" as CFString,
            "State:/Network/Service/[^/]+/IPv6" as CFString
        ]
        SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)
        if let source = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
            networkStoreRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        networkStore = store
    }

    private func handlePowerSourceNotification() {
        cachedBatteryPowerStatus = nil
        cachedBatteryPowerStatusAt = nil
        update()
    }

    private func pauseRealtimeForInactiveDisplay(now: Date, markInactive: () -> Void) {
        updateScreenTimer()
        markInactive()
        countingScreenTime = false
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        resetNetworkBaseline()
        updateRealtimeTimer()
        refreshMenu(now: now, forceSave: true)
    }

    private func resumeRealtimeAfterActiveDisplay() {
        let now = Date()
        resetNetworkBaseline()
        update()
        saveState()
        updateRealtimeTimer()
        if shouldRunRealtimeUpdates {
            if showNetworkSpeed {
                primeNetworkBaseline(at: now)
            }
            if showPower {
                samplePowerReading(now: now)
            }
            refreshPowerDisplay(now: now)
        }
    }

    @objc private func screensDidSleep() {
        pauseRealtimeForInactiveDisplay(now: Date()) {
            screenAwake = false
        }
    }

    @objc private func screensDidWake() {
        screenAwake = true
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        resumeRealtimeAfterActiveDisplay()
    }

    @objc private func systemWillSleep() {
        let now = Date()
        updateScreenTimer()
        systemAwake = false
        countingScreenTime = false
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        resetNetworkBaseline()
        updateRealtimeTimer()
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshMenu(now: now, forceSave: true)
    }

    @objc private func systemDidWake() {
        systemAwake = true
        screenAwake = true
        sessionActive = isSessionActive()
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        smcPowerReader.resetConnectionAfterWake()
        invalidateCachedNetworkInterface()
        cachedBatteryPowerStatus = nil
        cachedBatteryPowerStatusAt = nil
        resumeRealtimeAfterActiveDisplay()
    }

    @objc private func sessionDidResignActive() {
        pauseRealtimeForInactiveDisplay(now: Date()) {
            sessionActive = false
        }
    }

    @objc private func sessionDidBecomeActive() {
        sessionActive = isSessionActive()
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        resumeRealtimeAfterActiveDisplay()
    }

    @objc private func screenDidLock() {
        pauseRealtimeForInactiveDisplay(now: Date()) {
            sessionActive = false
        }
    }

    @objc private func screenDidUnlock() {
        sessionActive = isSessionActive()
        screenTickUptime = ProcessInfo.processInfo.systemUptime
        resumeRealtimeAfterActiveDisplay()
    }

    private func update() {
        let now = Date()
        guard let battery = isOnBattery() else {
            refreshMenu(now: now)
            return
        }
        let connected = isPowerAdapterConnected() ?? !battery
        let currentSessionActive = isSessionActive()
        var forceSave = false
        var powerSourceChanged = false

        let sessionChanged = sessionActive != currentSessionActive
        if sessionChanged {
            updateScreenTimer()
            forceSave = true
        }
        sessionActive = currentSessionActive
        if sessionChanged {
            updateRealtimeTimer()
            if shouldRunRealtimeUpdates && showNetworkSpeed && previousNetworkCounters == nil {
                primeNetworkBaseline(at: now)
            }
        }

        if connected != adapterConnected {
            if adapterConnected {
                updateChargingTimer(at: now)
            }
            adapterConnected = connected
            if connected {
                pluggedAt = now
                chargingSeconds = 0
            } else {
                pluggedAt = nil
            }
            powerSourceChanged = true
            forceSave = true
        }

        if battery != onBattery {
            updateScreenTimer()
            onBattery = battery
            if battery {
                unpluggedAt = now
                screenOnSeconds = 0
            } else {
                unpluggedAt = nil
            }
            countingScreenTime = false
            screenTickUptime = ProcessInfo.processInfo.systemUptime
            powerSourceChanged = true
            forceSave = true
        }

        if powerSourceChanged {
            cachedBatteryPowerStatus = nil
            cachedBatteryPowerStatusAt = nil
            if showPower && shouldRunRealtimeUpdates {
                samplePowerReading(now: now)
            }
        }

        updateScreenTimer()
        refreshMenu(now: now, forceSave: forceSave)
    }

    private func updateScreenTimer() {
        let uptime = ProcessInfo.processInfo.systemUptime
        let shouldCount = shouldCountScreenTime

        if shouldCount && countingScreenTime, let screenTickUptime {
            screenOnSeconds += max(0, uptime - screenTickUptime)
        }

        countingScreenTime = shouldCount
        screenTickUptime = uptime
    }

    private func updateChargingTimer(at now: Date) {
        guard adapterConnected, let pluggedAt else {
            return
        }
        chargingSeconds = max(0, now.timeIntervalSince(pluggedAt))
    }

    private var shouldCountScreenTime: Bool {
        onBattery && screenAwake && systemAwake && sessionActive
    }

    private func refreshMenu(now: Date, forceSave: Bool = false) {
        if isMenuOpen {
            let screenText = formatDuration(displayDuration(screenOnSeconds))
            let chargingText = formatDuration(displayDuration(chargingDuration(at: now)))
            timeItem.title = "Screen-on: \(screenText)"
            chargingItem.title = "Plugged in: \(chargingText)"
            refreshBatteryLevel()
        }
        refreshPowerDisplay(now: now)

        saveStateIfNeeded(now: now, force: forceSave)
        scheduleNextRefresh(now: now)
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else {
            return
        }

        button.title = ""
        button.image = nil
        button.imagePosition = .noImage

        statusIconView.imageScaling = .scaleProportionallyDown
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusIconView.widthAnchor.constraint(equalToConstant: Tuning.statusIconWidth),
            statusIconView.heightAnchor.constraint(equalToConstant: Tuning.statusIconWidth)
        ])

        statusPowerLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        statusPowerLabel.lineBreakMode = .byClipping
        statusPowerLabel.maximumNumberOfLines = 1
        statusPowerLabel.alignment = .left
        statusPowerSlotWidth = ceil(
            ("99.9W" as NSString).size(withAttributes: [.font: statusPowerLabel.font!]).width
        )
        statusPowerLabel.translatesAutoresizingMaskIntoConstraints = false
        statusPowerLabel.widthAnchor.constraint(equalToConstant: statusPowerSlotWidth).isActive = true

        for label in [statusDownloadLabel, statusUploadLabel] {
            label.font = .monospacedSystemFont(ofSize: 8, weight: .regular)
            label.lineBreakMode = .byClipping
            label.maximumNumberOfLines = 1
        }

        statusNetworkStack.orientation = .vertical
        statusNetworkStack.alignment = .leading
        statusNetworkStack.distribution = .fillEqually
        statusNetworkStack.spacing = -1
        statusNetworkStack.translatesAutoresizingMaskIntoConstraints = false
        statusNetworkStack.widthAnchor.constraint(equalToConstant: Tuning.statusNetworkWidth).isActive = true
        statusNetworkStack.addArrangedSubview(statusDownloadLabel)
        statusNetworkStack.addArrangedSubview(statusUploadLabel)

        statusContentStack.orientation = .horizontal
        statusContentStack.alignment = .centerY
        statusContentStack.spacing = Tuning.statusSpacing
        statusContentStack.addArrangedSubview(statusIconView)
        statusContentStack.addArrangedSubview(statusPowerLabel)
        statusContentStack.addArrangedSubview(statusNetworkStack)
        statusContentStack.setCustomSpacing(Tuning.statusMetricSpacing, after: statusPowerLabel)
        statusContentStack.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(statusContentStack)
        NSLayoutConstraint.activate([
            statusContentStack.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            statusContentStack.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
    }

    private func setStatusContent(
        power: String?,
        download: String?,
        upload: String?,
        symbolName: String?
    ) {
        guard let button = statusItem.button else {
            return
        }

        let powerSource: PowerSource
        switch currentPowerReading?.source {
        case .battery:
            powerSource = .battery
        case .powerAdapter:
            powerSource = .powerAdapter
        case nil:
            powerSource = onBattery ? .battery : .powerAdapter
        }
        if lastToolTipPowerSource != powerSource {
            button.toolTip = powerSource == .battery ? "MacTool — Battery" : "MacTool — Power adapter"
            lastToolTipPowerSource = powerSource
        }

        let newState = StatusBarRenderState(
            powerText: power,
            downloadText: download,
            uploadText: upload,
            symbolName: symbolName
        )
        guard newState != lastStatusRenderState else {
            return
        }

        let previous = lastStatusRenderState
        if newState.powerText != previous?.powerText {
            statusPowerLabel.stringValue = newState.powerText ?? ""
            statusPowerLabel.isHidden = newState.powerText == nil
        }

        if newState.downloadText != previous?.downloadText || newState.uploadText != previous?.uploadText {
            if let downloadText = newState.downloadText, let uploadText = newState.uploadText {
                if downloadText != previous?.downloadText {
                    statusDownloadLabel.stringValue = downloadText
                }
                if uploadText != previous?.uploadText {
                    statusUploadLabel.stringValue = uploadText
                }
                statusNetworkStack.isHidden = false
            } else {
                statusNetworkStack.isHidden = true
            }
        }

        if newState.symbolName != previous?.symbolName {
            if let symbolName = newState.symbolName,
               let image = rotatedStatusSymbol(symbolName) {
                statusIconView.image = image
                statusIconView.isHidden = false
            } else {
                statusIconView.image = nil
                statusIconView.isHidden = true
            }
        }

        let actualLayoutKey = StatusBarLayoutKey(
            showsIcon: !statusIconView.isHidden,
            showsPower: !statusPowerLabel.isHidden,
            showsNetwork: !statusNetworkStack.isHidden
        )
        if actualLayoutKey != lastStatusLayoutKey {
            updateStatusItemWidth()
            lastStatusLayoutKey = actualLayoutKey
        }
        lastStatusRenderState = newState
    }

    private func rotatedStatusSymbol(_ name: String) -> NSImage? {
        if let cached = rotatedStatusIconCache[name] {
            return cached
        }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        image.isTemplate = true
        let configuredImage = image.withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) ?? image
        let rotated = rotateImageClockwise(configuredImage)
        rotatedStatusIconCache[name] = rotated
        return rotated
    }

    private func rotateImageClockwise(_ image: NSImage) -> NSImage {
        let rotatedSize = NSSize(width: image.size.height, height: image.size.width)
        let rotated = NSImage(size: rotatedSize)
        rotated.lockFocus()
        let transform = NSAffineTransform()
        transform.translateX(by: rotatedSize.width, yBy: 0)
        transform.rotate(byDegrees: 90)
        transform.concat()
        image.draw(at: .zero, from: NSRect(origin: .zero, size: image.size), operation: .sourceOver, fraction: 1)
        rotated.unlockFocus()
        rotated.isTemplate = true
        return rotated
    }

    private func updateStatusItemWidth() {
        let visibleWidths = [
            statusIconView.isHidden ? nil : Tuning.statusIconWidth,
            statusPowerLabel.isHidden ? nil : statusPowerSlotWidth,
            statusNetworkStack.isHidden ? nil : Tuning.statusNetworkWidth
        ].compactMap { $0 }
        let spacing = CGFloat(max(0, visibleWidths.count - 1)) * statusContentStack.spacing
        let metricSpacingAdjustment = Tuning.statusMetricSpacing - Tuning.statusSpacing
        let extraPowerSpacing = !statusPowerLabel.isHidden && !statusNetworkStack.isHidden
            ? metricSpacingAdjustment
            : 0
        statusItem.length = ceil(
            visibleWidths.reduce(0, +)
                + spacing
                + extraPowerSpacing
        ) + Tuning.statusHorizontalPadding
    }

    private func menuSymbol(_ name: String) -> NSImage? {
        if let cached = menuSymbolCache[name] {
            return cached
        }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        image.isTemplate = true
        menuSymbolCache[name] = image
        return image
    }

    private func scheduleNextRefresh(now: Date) {
        refreshTimer?.invalidate()
        refreshTimer = nil

        guard systemAwake else {
            return
        }

        let interval = nextRefreshInterval(now: now)
        let timer = Timer(timeInterval: interval, target: self, selector: #selector(updateFromTimer), userInfo: nil, repeats: false)
        timer.tolerance = min(Tuning.refreshTolerance, max(0.5, interval * 0.1))
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func nextRefreshInterval(now: Date) -> TimeInterval {
        let activeSeconds: TimeInterval?
        if adapterConnected, let pluggedAt {
            activeSeconds = max(0, now.timeIntervalSince(pluggedAt))
        } else if shouldCountScreenTime {
            activeSeconds = screenOnSeconds
        } else {
            activeSeconds = nil
        }

        guard let activeSeconds else {
            return Tuning.refreshInterval
        }

        let remainder = activeSeconds.truncatingRemainder(dividingBy: 60)
        let secondsUntilNextMinute = remainder == 0 ? 60 : 60 - remainder
        return min(Tuning.refreshInterval, max(1, secondsUntilNextMinute))
    }

    private var shouldRunRealtimeUpdates: Bool {
        (showPower || showNetworkSpeed) && screenAwake && systemAwake && sessionActive
    }

    private func updatePowerMonitoring() {
        if showPower {
            samplePowerReading(now: Date())
        } else {
            currentPowerReading = nil
            powerWarmupSamplesRemaining = 0
            cachedBatteryPowerStatus = nil
            cachedBatteryPowerStatusAt = nil
            resetPowerFlowTracking()
        }
        updateRealtimeTimer()
    }

    private func samplePowerReading(now: Date) {
        let reading = readBatteryPower(now: now)
        if powerWarmupSamplesRemaining > 0 {
            powerWarmupSamplesRemaining -= 1
            currentPowerReading = nil
            return
        }
        currentPowerReading = reading
    }

    private func resetPowerFlowTracking(lastAdapterConnected: Bool? = nil) {
        lastPowerAdapterConnected = lastAdapterConnected
        stablePluggedPowerFlow = .adapter
        pendingPluggedPowerFlow = nil
        pendingPluggedPowerFlowCount = 0
    }

    private func resetNetworkBaseline() {
        previousNetworkCounters = nil
        previousNetworkSampleAt = nil
    }

    private func primeNetworkBaseline(at now: Date) {
        let counters = readNetworkCounters()
        previousNetworkCounters = counters
        previousNetworkSampleAt = now
        currentNetworkSpeed = counters == nil
            ? nil
            : NetworkSpeed(downloadBytesPerSecond: 0, uploadBytesPerSecond: 0)
    }

    private func updateNetworkMonitoring() {
        resetNetworkBaseline()

        if showNetworkSpeed {
            primeNetworkBaseline(at: Date())
        } else {
            currentNetworkSpeed = nil
        }
        updateRealtimeTimer()
    }

    private func updateRealtimeTimer() {
        realtimeTimer?.invalidate()
        realtimeTimer = nil

        guard let cadence = RealtimeCadence.resolve(
            showPower: showPower,
            showNetworkSpeed: showNetworkSpeed,
            isDisplayActive: screenAwake && systemAwake && sessionActive
        ) else {
            return
        }

        realtimePowerSampleStride = cadence.powerSampleStride
        realtimeTickCount = 0

        let timer = Timer(
            timeInterval: cadence.interval,
            target: self,
            selector: #selector(updateRealtimeFromTimer),
            userInfo: nil,
            repeats: true
        )
        timer.tolerance = cadence.tolerance
        realtimeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshPowerDisplay(now: Date) {
        let powerText = showPower ? (currentPowerReading.map { formatCompactPower($0.watts) } ?? "--W") : nil
        let downloadText: String?
        let uploadText: String?
        if showNetworkSpeed {
            if let currentNetworkSpeed {
                downloadText = "↓\(formatCompactByteRate(currentNetworkSpeed.downloadBytesPerSecond))"
                uploadText = "↑\(formatCompactByteRate(currentNetworkSpeed.uploadBytesPerSecond))"
            } else {
                downloadText = "↓--"
                uploadText = "↑--"
            }
        } else {
            downloadText = nil
            uploadText = nil
        }

        if isMenuOpen {
            powerItem.isHidden = !showPower
            batteryPowerItem.isHidden = !showPower || currentPowerReading?.source != .powerAdapter
            networkItem.isHidden = !showNetworkSpeed
            powerToggleItem.state = showPower ? .on : .off
            networkToggleItem.state = showNetworkSpeed ? .on : .off

            if let currentPowerReading, showPower {
                if currentPowerReading.source == .powerAdapter {
                    powerItem.image = menuSymbol("powerplug.fill")
                    powerItem.title = "System Power: \(formatPowerWatts(currentPowerReading.watts))"
                    batteryPowerItem.image = menuSymbol(batteryPowerSymbolName(for: currentPowerReading.flow))
                    if currentPowerReading.flow == .chargeLimited {
                        if let limit = currentPowerReading.chargeLimitPercent {
                            batteryPowerItem.title = "Charging Paused (limit reached at \(limit)%)"
                        } else {
                            batteryPowerItem.title = "Charging Paused (limit reached)"
                        }
                    } else if let batteryWatts = currentPowerReading.batteryWatts {
                        batteryPowerItem.title = "Battery Power: \(formatBatteryPower(batteryWatts, flow: currentPowerReading.flow))"
                    } else {
                        batteryPowerItem.title = "Battery Power: unavailable"
                    }
                } else {
                    powerItem.image = menuSymbol("battery.100")
                    powerItem.title = "Power: \(formatPower(currentPowerReading))"
                }
            } else {
                powerItem.image = menuSymbol("bolt.fill")
                powerItem.title = "Power: unavailable"
                batteryPowerItem.title = "Battery Power: unavailable"
            }

            if let currentNetworkSpeed, showNetworkSpeed {
                networkItem.title = "Network: \(formatNetworkMenu(currentNetworkSpeed))"
            } else {
                networkItem.title = "Network: unavailable"
            }
        }

        setStatusContent(
            power: powerText,
            download: downloadText,
            upload: uploadText,
            symbolName: currentPowerReading.map(statusPowerSymbolName)
                ?? (onBattery ? "battery.100" : "powerplug.fill")
        )
    }

    private func statusPowerSymbolName(for reading: PowerReading) -> String {
        reading.source == .powerAdapter ? "powerplug.fill" : "battery.100"
    }

    private func batteryPowerSymbolName(for flow: PowerFlow) -> String {
        switch flow {
        case .charging:
            return "bolt.fill"
        case .discharging:
            return "battery.100"
        case .adapter:
            return "powerplug.fill"
        case .chargeLimited:
            return "pause.circle.fill"
        }
    }

    private func sampleNetworkSpeed(at now: Date) {
        let counters = readNetworkCounters()
        defer {
            previousNetworkCounters = counters
            previousNetworkSampleAt = now
        }

        guard let counters,
              let previousNetworkCounters,
              let previousNetworkSampleAt,
              counters.interface == previousNetworkCounters.interface
        else {
            currentNetworkSpeed = nil
            return
        }

        let elapsed = now.timeIntervalSince(previousNetworkSampleAt)
        guard elapsed > 0,
              elapsed <= Tuning.networkElapsedCap,
              let downloadBytesPerSecond = NetworkRateCalculator.bytesPerSecond(
                current: counters.receivedBytes,
                previous: previousNetworkCounters.receivedBytes,
                elapsed: elapsed
              ),
              let uploadBytesPerSecond = NetworkRateCalculator.bytesPerSecond(
                current: counters.sentBytes,
                previous: previousNetworkCounters.sentBytes,
                elapsed: elapsed
              )
        else {
            currentNetworkSpeed = nil
            return
        }

        currentNetworkSpeed = NetworkSpeed(
            downloadBytesPerSecond: downloadBytesPerSecond,
            uploadBytesPerSecond: uploadBytesPerSecond
        )
    }

    private func invalidateCachedNetworkInterface() {
        networkInterfaceNeedsRefresh = true
        cachedPrimaryInterface = nil
        cachedPrimaryInterfaceCString = nil
    }

    private func handleNetworkConfigurationChange() {
        invalidateCachedNetworkInterface()
    }

    private func readNetworkCounters() -> NetworkCounters? {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0, let firstAddress else {
            return nil
        }
        defer { freeifaddrs(firstAddress) }

        if networkInterfaceNeedsRefresh || cachedPrimaryInterface == nil || cachedPrimaryInterfaceCString == nil {
            refreshCachedPrimaryInterface(in: firstAddress)
        }

        if let interfaceName = cachedPrimaryInterface,
           let interfaceCString = cachedPrimaryInterfaceCString,
           let counters = findLinkCounters(
            in: firstAddress,
            matchingCString: interfaceCString,
            interfaceName: interfaceName
           ) {
            return counters
        }

        // The cached interface disappeared or went down; refresh once against the same snapshot.
        refreshCachedPrimaryInterface(in: firstAddress)
        guard let interfaceName = cachedPrimaryInterface,
              let interfaceCString = cachedPrimaryInterfaceCString else {
            return nil
        }
        return findLinkCounters(
            in: firstAddress,
            matchingCString: interfaceCString,
            interfaceName: interfaceName
        )
    }

    private func refreshCachedPrimaryInterface(in firstAddress: UnsafeMutablePointer<ifaddrs>) {
        networkInterfaceNeedsRefresh = false
        guard let interfaceName = primaryNetworkInterface(in: firstAddress) else {
            cachedPrimaryInterface = nil
            cachedPrimaryInterfaceCString = nil
            return
        }
        cachedPrimaryInterface = interfaceName
        cachedPrimaryInterfaceCString = Array(interfaceName.utf8CString)
    }

    private func findLinkCounters(
        in firstAddress: UnsafeMutablePointer<ifaddrs>,
        matchingCString target: [CChar],
        interfaceName: String
    ) -> NetworkCounters? {
        let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
        return target.withUnsafeBufferPointer { targetBuffer -> NetworkCounters? in
            guard let targetPointer = targetBuffer.baseAddress else {
                return nil
            }
            var address: UnsafeMutablePointer<ifaddrs>? = firstAddress
            while let current = address {
                let interface = current.pointee
                address = interface.ifa_next

                guard let socketAddress = interface.ifa_addr,
                      Int32(socketAddress.pointee.sa_family) == AF_LINK,
                      interface.ifa_flags & requiredFlags == requiredFlags,
                      let dataPointer = interface.ifa_data,
                      let namePointer = interface.ifa_name,
                      strcmp(namePointer, targetPointer) == 0
                else {
                    continue
                }
                let data = dataPointer.assumingMemoryBound(to: if_data.self).pointee
                return NetworkCounters(
                    interface: interfaceName,
                    receivedBytes: UInt64(data.ifi_ibytes),
                    sentBytes: UInt64(data.ifi_obytes)
                )
            }
            return nil
        }
    }

    private func primaryNetworkInterface(in firstAddress: UnsafeMutablePointer<ifaddrs>) -> String? {
        if let networkStore {
            for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
                if let value = SCDynamicStoreCopyValue(networkStore, key as CFString) as? [String: Any],
                   let interface = value["PrimaryInterface"] as? String {
                    return interface.hasPrefix("utun")
                        ? physicalNetworkInterface(in: firstAddress) ?? interface
                        : interface
                }
            }
        }
        return activePhysicalNetworkInterface(in: firstAddress)
    }

    private func physicalNetworkInterface(in firstAddress: UnsafeMutablePointer<ifaddrs>) -> String? {
        if let networkStore,
           let setup = SCDynamicStoreCopyValue(
            networkStore,
            "Setup:/Network/Global/IPv4" as CFString
        ) as? [String: Any],
        let serviceOrder = setup["ServiceOrder"] as? [String] {
            for serviceID in serviceOrder {
                for family in ["IPv4", "IPv6"] {
                    let key = "State:/Network/Service/\(serviceID)/\(family)" as CFString
                    guard let state = SCDynamicStoreCopyValue(networkStore, key) as? [String: Any],
                          let interface = (state["InterfaceName"] ?? state["ConfirmedInterfaceName"]) as? String,
                          !interface.hasPrefix("utun"),
                          interface != "lo0",
                          isNetworkInterfaceActive(interface, in: firstAddress)
                    else {
                        continue
                    }
                    return interface
                }
            }
        }
        return activePhysicalNetworkInterface(in: firstAddress)
    }

    private func activePhysicalNetworkInterface(in firstAddress: UnsafeMutablePointer<ifaddrs>) -> String? {
        let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
        var bestMatch: (name: String, bytes: UInt64)?
        var address: UnsafeMutablePointer<ifaddrs>? = firstAddress
        while let current = address {
            let interface = current.pointee
            address = interface.ifa_next

            guard let namePointer = interface.ifa_name,
                  let socketAddress = interface.ifa_addr,
                  Int32(socketAddress.pointee.sa_family) == AF_LINK,
                  interface.ifa_flags & requiredFlags == requiredFlags,
                  let dataPointer = interface.ifa_data
            else {
                continue
            }

            let name = String(cString: namePointer)
            guard name.hasPrefix("en") else {
                continue
            }

            let data = dataPointer.assumingMemoryBound(to: if_data.self).pointee
            let bytes = UInt64(data.ifi_ibytes) + UInt64(data.ifi_obytes)
            if bytes > (bestMatch?.bytes ?? 0) {
                bestMatch = (name, bytes)
            }
        }
        return bestMatch?.name
    }

    private func isNetworkInterfaceActive(
        _ targetName: String,
        in firstAddress: UnsafeMutablePointer<ifaddrs>
    ) -> Bool {
        let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
        let targetCString = Array(targetName.utf8CString)
        return targetCString.withUnsafeBufferPointer { targetBuffer -> Bool in
            guard let targetPointer = targetBuffer.baseAddress else {
                return false
            }
            var address: UnsafeMutablePointer<ifaddrs>? = firstAddress
            while let current = address {
                let interface = current.pointee
                address = interface.ifa_next

                guard let socketAddress = interface.ifa_addr,
                      Int32(socketAddress.pointee.sa_family) == AF_LINK,
                      let namePointer = interface.ifa_name,
                      strcmp(namePointer, targetPointer) == 0 else {
                    continue
                }
                return interface.ifa_flags & requiredFlags == requiredFlags
            }
            return false
        }
    }

    private func isOnBattery() -> Bool? {
        guard let unmanaged = IOPSGetProvidingPowerSourceType(nil) else {
            return nil
        }
        let source = unmanaged.takeUnretainedValue() as String
        return source == kIOPSBatteryPowerValue
    }

    private func isPowerAdapterConnected() -> Bool? {
        BatteryReader.readExternalConnected()
    }

    private func refreshBatteryLevel() {
        guard let reading = readBatteryLevel() else {
            batteryLevelItem.title = "Battery: unavailable"
            return
        }
        batteryLevelItem.title = "Battery: \(reading.rawPercent)%"
    }

    private func readBatteryLevel() -> BatteryLevelReading? {
        guard let snapshot = BatteryReader.readSnapshot(),
              let rawPercent = snapshot.rawPercent else {
            return nil
        }
        return BatteryLevelReading(rawPercent: rawPercent)
    }

    @objc private func showBatteryInfo() {
        let info = readBatteryInfo()
        let alert = NSAlert()
        alert.messageText = "电池信息"
        alert.informativeText = ""
        alert.alertStyle = .informational
        alert.addButton(withTitle: "关闭")

        // Use monospace font so CJK/number alignment works correctly
        let monoFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let attributed = NSAttributedString(
            string: info,
            attributes: [.font: monoFont]
        )
        alert.accessoryView = {
            let textView = NSTextField(labelWithAttributedString: attributed)
            textView.maximumNumberOfLines = 0
            textView.preferredMaxLayoutWidth = 320
            return textView
        }()
        alert.runModal()
    }

    private func readBatteryInfo() -> String {
        guard let snapshot = BatteryReader.readSnapshot() else {
            return "无法读取电池信息。"
        }

        var lines: [String] = []
        if let designCapacity = snapshot.designCapacityMAh {
            lines.append("  设计容量　　　\(designCapacity) mAh")
        }
        if let fullChargeCapacity = snapshot.fullChargeCapacityMAh {
            lines.append("  实际最大容量　\(fullChargeCapacity) mAh")
        }
        if let remainingCapacity = snapshot.remainingCapacityMAh {
            lines.append("  当前剩余容量　\(remainingCapacity) mAh")
        }
        if let voltage = snapshot.voltageMillivolts {
            lines.append("  电压　　　　　\(Int(voltage.rounded())) mV (\(String(format: "%.1f", voltage / 1000)) V)")
        }
        if let remainingCapacity = snapshot.remainingCapacityMAh,
           let voltage = snapshot.voltageMillivolts {
            lines.append("  当前剩余能量　\(String(format: "%.1f", Double(remainingCapacity) * voltage / 1_000_000)) Wh")
        }
        if let designCapacity = snapshot.designCapacityMAh,
           let fullChargeCapacity = snapshot.fullChargeCapacityMAh,
           designCapacity > 0 {
            lines.append("  健康度　　　　\(String(format: "%.1f", Double(fullChargeCapacity) / Double(designCapacity) * 100))%")
        }
        if let cycleCount = snapshot.cycleCount {
            lines.append("  循环次数　　　\(cycleCount)")
        }
        return lines.isEmpty ? "无法读取电池信息。" : lines.joined(separator: "\n")
    }

    private func pluggedBatteryPowerStatus(now: Date) -> BatteryPowerStatus? {
        if let cached = cachedBatteryPowerStatus,
           let cachedAt = cachedBatteryPowerStatusAt,
           now.timeIntervalSince(cachedAt) < Tuning.pluggedStatusRefreshInterval {
            return cached
        }
        let fresh = BatteryReader.readPowerStatus()
        cachedBatteryPowerStatus = fresh
        cachedBatteryPowerStatusAt = now
        return fresh
    }

    private func readBatteryPower(now: Date) -> PowerReading? {
        if !adapterConnected {
            if let dischargingWatts = smcPowerReader.readDischargingWatts() {
                resetPowerFlowTracking(lastAdapterConnected: false)
                return PowerReading(
                    watts: dischargingWatts,
                    batteryWatts: nil,
                    source: .battery,
                    flow: .discharging,
                    chargeLimitPercent: nil
                )
            }

            guard let status = BatteryReader.readPowerStatus() else {
                return nil
            }
            if status.externalConnected == true {
                cachedBatteryPowerStatus = status
                cachedBatteryPowerStatusAt = now
            }
            resetPowerFlowTracking(lastAdapterConnected: false)
            guard let voltageMillivolts = status.voltageMillivolts,
                  let currentMilliamps = status.currentMilliamps,
                  voltageMillivolts > 0,
                  voltageMillivolts < 30_000,
                  abs(currentMilliamps) < 50_000 else {
                return nil
            }
            let fallbackBatteryWatts = abs(voltageMillivolts * currentMilliamps) / 1_000_000
            return PowerReading(
                watts: fallbackBatteryWatts,
                batteryWatts: nil,
                source: .battery,
                flow: .discharging,
                chargeLimitPercent: nil
            )
        }

        let smcOutcome = smcPowerReader.readAdapterPowerSampleOutcome()
        let smcAdapterSample: SMCPowerReader.AdapterPowerSample?
        let telemetryAdapterSample: BatterySnapshot.AdapterPowerSample?
        switch smcOutcome {
        case .transientMismatch:
            return currentPowerReading
        case .sample(let sample):
            smcAdapterSample = sample
            telemetryAdapterSample = nil
        case .unavailable:
            smcAdapterSample = nil
            telemetryAdapterSample = BatteryReader.readPowerTelemetrySample()
        }

        let status = pluggedBatteryPowerStatus(now: now)
        let currentMilliamps = status?.currentMilliamps
        let chargeLimited = status.map { status in
            !status.isCharging
                && !status.fullyCharged
                && status.currentMilliamps.map { abs($0) <= 50 } == true
                && status.systemPercent.map { $0 < 100 } == true
        } ?? false
        let adapterSystemWatts = smcAdapterSample?.systemWatts
            ?? telemetryAdapterSample?.systemWatts
        let adapterBatteryWatts = smcAdapterSample?.batteryWatts
            ?? telemetryAdapterSample?.batteryWatts
        guard let flow = stabilizedPowerFlow(
            physicallyConnected: true,
            smcBatteryWatts: adapterBatteryWatts,
            fallbackCurrentMilliamps: currentMilliamps ?? 0,
            chargeLimited: chargeLimited
        ) else {
            // Hold the last rendered state across the first neutral sample after
            // plugging in, instead of flashing an adapter icon for one frame.
            return currentPowerReading
        }

        let systemWatts: Double?
        if let adapterSystemWatts {
            systemWatts = adapterSystemWatts
        } else if smcPowerReader.isAvailable {
            systemWatts = smcPowerReader.readSystemWatts()
        } else {
            systemWatts = nil
        }
        guard let systemWatts else {
            return currentPowerReading
        }
        return PowerReading(
            watts: systemWatts,
            // Keep both plugged-in values on the same SMC sampling boundary.
            // Battery gauge current updates much more slowly and can otherwise
            // make the displayed total exceed the adapter input by a wide margin.
            batteryWatts: flow == .chargeLimited
                ? 0
                : adapterBatteryWatts.map(abs),
            source: .powerAdapter,
            flow: flow,
            chargeLimitPercent: flow == .chargeLimited
                ? status?.systemPercent
                : nil
        )
    }

    private func stabilizedPowerFlow(
        physicallyConnected: Bool,
        smcBatteryWatts: Double?,
        fallbackCurrentMilliamps: Double,
        chargeLimited: Bool
    ) -> PowerFlow? {
        guard physicallyConnected else {
            lastPowerAdapterConnected = false
            stablePluggedPowerFlow = .adapter
            pendingPluggedPowerFlow = nil
            pendingPluggedPowerFlowCount = 0
            return .discharging
        }

        let candidate: PowerFlow
        if chargeLimited {
            candidate = .chargeLimited
        } else if let smcBatteryWatts {
            if smcBatteryWatts > 1 {
                candidate = .charging
            } else if smcBatteryWatts < -1 {
                candidate = .discharging
            } else if abs(smcBatteryWatts) <= 0.5 {
                candidate = .adapter
            } else {
                candidate = stablePluggedPowerFlow
            }
        } else if fallbackCurrentMilliamps > 50 {
            candidate = .charging
        } else if fallbackCurrentMilliamps < -50 {
            candidate = .discharging
        } else {
            candidate = .adapter
        }

        // A neutral first sample is common while the adapter handshake settles.
        // Wait for one more neutral sample, but accept a decisive flow immediately.
        if lastPowerAdapterConnected != true {
            lastPowerAdapterConnected = true
            if candidate == .adapter {
                stablePluggedPowerFlow = .adapter
                pendingPluggedPowerFlow = .adapter
                pendingPluggedPowerFlowCount = 1
                return nil
            }
            stablePluggedPowerFlow = candidate
            pendingPluggedPowerFlow = nil
            pendingPluggedPowerFlowCount = 0
            return candidate
        }

        if pendingPluggedPowerFlow == .adapter,
           pendingPluggedPowerFlowCount == 1,
           candidate != .adapter {
            stablePluggedPowerFlow = candidate
            pendingPluggedPowerFlow = nil
            pendingPluggedPowerFlowCount = 0
            return candidate
        }

        guard candidate != stablePluggedPowerFlow else {
            pendingPluggedPowerFlow = nil
            pendingPluggedPowerFlowCount = 0
            return stablePluggedPowerFlow
        }

        if pendingPluggedPowerFlow == candidate {
            pendingPluggedPowerFlowCount += 1
        } else {
            pendingPluggedPowerFlow = candidate
            pendingPluggedPowerFlowCount = 1
        }

        if pendingPluggedPowerFlowCount >= 2 {
            stablePluggedPowerFlow = candidate
            pendingPluggedPowerFlow = nil
            pendingPluggedPowerFlowCount = 0
            return candidate
        }
        // Keep the previous icon, sign, and value together while a transition
        // is awaiting its second confirming sample.
        return nil
    }

    private func formatPower(_ reading: PowerReading) -> String {
        switch reading.flow {
        case .charging:
            return String(format: "+%.1f W", reading.watts)
        case .discharging:
            return String(format: "-%.1f W", reading.watts)
        case .adapter:
            return String(format: "%.1f W", reading.watts)
        case .chargeLimited:
            return String(format: "%.1f W", reading.watts)
        }
    }

    private func formatPowerWatts(_ watts: Double) -> String {
        String(format: "%.1f W", watts)
    }

    private func formatBatteryPower(_ watts: Double, flow: PowerFlow) -> String {
        switch flow {
        case .charging:
            return String(format: "+%.1f W", watts)
        case .discharging:
            return String(format: "-%.1f W", watts)
        case .adapter:
            return String(format: "%.1f W", watts)
        case .chargeLimited:
            return "Paused"
        }
    }

    private func formatCompactPower(_ watts: Double) -> String {
        if watts >= 99.95 {
            return "\(min(999, Int(watts.rounded())))W"
        }
        return String(format: "%.1fW", watts)
    }

    private func formatNetworkMenu(_ speed: NetworkSpeed) -> String {
        "↓\(formatByteRate(speed.downloadBytesPerSecond))  ↑\(formatByteRate(speed.uploadBytesPerSecond))"
    }

    private func formatByteRate(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        if value >= 1_048_576 {
            return String(format: "%.1f MB/s", value / 1_048_576)
        }
        if value >= 1_024 {
            return String(format: "%.1f KB/s", value / 1_024)
        }
        return String(format: "%.0f B/s", value)
    }

    private func formatCompactByteRate(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        if value >= 1_048_576 * 1_000 {
            return compactRateValue(value / 1_073_741_824, unit: "G")
        }
        if value >= 1_024 * 1_000 {
            return compactRateValue(value / 1_048_576, unit: "M")
        }
        if value >= 1_000 {
            return compactRateValue(value / 1_024, unit: "K")
        }
        return String(format: "%.0fB", value)
    }

    private func compactRateValue(_ value: Double, unit: String) -> String {
        if value < 9.95 {
            return String(format: "%.1f%@", value, unit)
        }
        return "\(min(999, Int(value.rounded(.down))))\(unit)"
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return String(format: "%02d:%02d", hours, minutes)
    }

    private func displayDuration(_ seconds: TimeInterval) -> TimeInterval {
        floor(max(0, seconds) / 60) * 60
    }

    private func chargingDuration(at now: Date) -> TimeInterval {
        guard adapterConnected, let pluggedAt else {
            return chargingSeconds
        }
        return max(0, now.timeIntervalSince(pluggedAt))
    }

    private func isSessionActive() -> Bool {
        guard let dictionary = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return true
        }
        return (dictionary["CGSSessionScreenIsLocked"] as? Bool) != true
    }

    private func restoreSavedState() {
        let defaults = UserDefaults.standard
        let savedOnBattery = defaults.bool(forKey: DefaultsKey.onBattery)
        let battery = isOnBattery() ?? savedOnBattery
        let savedAdapterConnected = defaults.object(forKey: DefaultsKey.adapterConnected) == nil
            ? !savedOnBattery
            : defaults.bool(forKey: DefaultsKey.adapterConnected)
        let connected = isPowerAdapterConnected() ?? !battery
        let savedUnpluggedAt = defaults.double(forKey: DefaultsKey.unpluggedAt)
        let savedPluggedAt = defaults.double(forKey: DefaultsKey.pluggedAt)

        defaults.removeObject(forKey: "showTime")
        if defaults.object(forKey: DefaultsKey.showPower) != nil {
            showPower = defaults.bool(forKey: DefaultsKey.showPower)
        }
        if defaults.object(forKey: DefaultsKey.showNetworkSpeed) != nil {
            showNetworkSpeed = defaults.bool(forKey: DefaultsKey.showNetworkSpeed)
        }

        onBattery = battery
        adapterConnected = connected
        screenOnSeconds = max(0, defaults.double(forKey: DefaultsKey.screenOnSeconds))
        chargingSeconds = max(0, defaults.double(forKey: DefaultsKey.chargingSeconds))

        if battery {
            unpluggedAt = savedUnpluggedAt > 0 ? Date(timeIntervalSince1970: savedUnpluggedAt) : Date()
            if !savedOnBattery {
                screenOnSeconds = 0
            }
        } else {
            unpluggedAt = nil
        }

        if connected {
            if savedAdapterConnected, savedPluggedAt > 0 {
                pluggedAt = Date(timeIntervalSince1970: savedPluggedAt)
            } else {
                pluggedAt = Date()
                chargingSeconds = 0
            }
        } else {
            pluggedAt = nil
        }

        if shouldCountScreenTime {
            countingScreenTime = true
        } else {
            countingScreenTime = false
        }
        screenTickUptime = ProcessInfo.processInfo.systemUptime
    }

    private func saveStateIfNeeded(now: Date, force: Bool = false) {
        guard force || lastSavedAt == nil || now.timeIntervalSince(lastSavedAt!) >= Tuning.saveInterval else {
            return
        }
        saveState()
    }

    private func saveState() {
        let defaults = UserDefaults.standard
        lastSavedAt = Date()

        defaults.set(onBattery, forKey: DefaultsKey.onBattery)
        defaults.set(adapterConnected, forKey: DefaultsKey.adapterConnected)
        defaults.set(screenOnSeconds, forKey: DefaultsKey.screenOnSeconds)
        defaults.set(chargingDuration(at: Date()), forKey: DefaultsKey.chargingSeconds)
        defaults.removeObject(forKey: "dischargedEnergyWh")
        defaults.removeObject(forKey: "chargedEnergyWh")

        if onBattery {
            defaults.set(unpluggedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970, forKey: DefaultsKey.unpluggedAt)
        } else {
            defaults.removeObject(forKey: DefaultsKey.unpluggedAt)
        }

        if adapterConnected {
            defaults.set(pluggedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970, forKey: DefaultsKey.pluggedAt)
        } else {
            defaults.removeObject(forKey: DefaultsKey.pluggedAt)
        }
    }
}

@MainActor
private func printDiagnostics() {
    print("MacTool diagnostics")
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

    if let snapshot = BatteryReader.readSnapshot() {
        print("battery.systemPercent=\(snapshot.systemPercent.map(String.init) ?? "unavailable")")
        print("battery.rawPercent=\(snapshot.rawPercent.map(String.init) ?? "unavailable")")
        print("battery.designCapacityMAh=\(snapshot.designCapacityMAh.map(String.init) ?? "unavailable")")
        print("battery.fullChargeCapacityMAh=\(snapshot.fullChargeCapacityMAh.map(String.init) ?? "unavailable")")
        print("battery.remainingCapacityMAh=\(snapshot.remainingCapacityMAh.map(String.init) ?? "unavailable")")
        print("battery.voltageMillivolts=\(snapshot.voltageMillivolts.map { String(format: "%.0f", $0) } ?? "unavailable")")
        print("battery.currentMilliamps=\(snapshot.currentMilliamps.map { String(format: "%.0f", $0) } ?? "unavailable")")
        print("battery.externalConnected=\(snapshot.externalConnected.map(String.init) ?? "unavailable")")
        print("battery.cycleCount=\(snapshot.cycleCount.map(String.init) ?? "unavailable")")
        if let sample = snapshot.adapterPowerSample {
            print("telemetry.inputWatts=\(String(format: "%.3f", sample.inputWatts))")
            print("telemetry.systemWatts=\(String(format: "%.3f", sample.systemWatts))")
            print("telemetry.batteryWatts=\(String(format: "%.3f", sample.batteryWatts))")
        } else {
            print("telemetry=unavailable")
        }
    } else {
        print("battery=unavailable")
    }

    let smc = SMCPowerReader()
    if let sample = smc.readAdapterPowerSample() {
        print("smc.inputWatts=\(String(format: "%.3f", sample.inputWatts))")
        print("smc.systemWatts=\(String(format: "%.3f", sample.systemWatts))")
        print("smc.batteryWatts=\(String(format: "%.3f", sample.batteryWatts))")
    } else if let watts = smc.readDischargingWatts() {
        print("smc.dischargingWatts=\(String(format: "%.3f", watts))")
    } else {
        print("smc=unavailable")
    }
}

if CommandLine.arguments.contains("--diagnostics") {
    printDiagnostics()
} else {
    let app = NSApplication.shared
    let delegate = MacToolApp()
    app.delegate = delegate
    app.run()
}

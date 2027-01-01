import Foundation
import SwiftUI
import UIKit
import CoreBluetooth

/// UIApplication 的自动锁屏开关由所有窗口共用。仅最后一个任务结束时恢复原值。
@MainActor
struct ScreenAwake {
    private static var holders: Set<UUID> = []
    private static var previous = false
    private let id = UUID()

    init() {
        if Self.holders.isEmpty {
            Self.previous = UIApplication.shared.isIdleTimerDisabled
        }
        Self.holders.insert(id)
        Self.reapplyIfNeeded()
    }

    static func reapplyIfNeeded() {
        guard !holders.isEmpty else { return }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func release() {
        guard Self.holders.remove(id) != nil, Self.holders.isEmpty else { return }
        UIApplication.shared.isIdleTimerDisabled = Self.previous
    }
}

struct ConfirmState: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmLabel: String
    let destructive: Bool
    let onConfirm: () -> Void
    var onCancel: (() -> Void)? = nil
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case light, dark, system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .system: return "系统"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

enum TftWriteTransport: String, Codable, CaseIterable {
    case wifi = "Wi-Fi"
    case bluetooth = "蓝牙"

    var instructions: String {
        switch self {
        case .wifi: return "将通过 Wi-Fi 写入 TFT。请允许加入仪表热点和访问本地网络，写入时保持 App 在前台。"
        case .bluetooth: return "将通过蓝牙写入 TFT。写入时请保持车辆蓝牙连接。"
        }
    }
}

struct OtaTelemetry: Equatable {
    var firmwareTitle: String = ""
    var transportLabel: String = ""
    var packetSize: Int = TftWiFiOta.packetSize
    var totalBytes: Int = 0
    var sentBytes: Int = 0
    var packetIndex: Int = 0
    var packetCount: Int = 0
    var bytesPerSecond: Double = 0
    var elapsedSeconds: TimeInterval = 0
    var etaText: String = "计算中"
    var percent: Int = 0

    var hasData: Bool { totalBytes > 0 || packetCount > 0 }
    var isVerifyingOnDash: Bool { packetCount > 0 && packetIndex >= packetCount && percent < 100 }

    var formattedSentAndTotal: String {
        guard totalBytes > 0 else { return "-" }
        return "\(Self.formatBytes(sentBytes)) / \(Self.formatBytes(totalBytes))"
    }

    var formattedSpeed: String {
        guard bytesPerSecond > 0 else { return "-" }
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.2f MB/s", bytesPerSecond / 1_048_576)
        }
        return String(format: "%.1f KB/s", bytesPerSecond / 1024)
    }

    var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.2f MB", Double(bytes) / 1_048_576)
        }
        if bytes >= 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        }
        return "\(bytes) B"
    }
}

struct TftWiFiLatencyReport: Equatable {
    let ssid: String
    let host: String
    let port: Int
    let samples: [Int]
    let attempts: Int
    let testedAt: Date

    var minMs: Int? { samples.min() }
    var maxMs: Int? { samples.max() }
    var avgMs: Int? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +) / samples.count
    }
    var qualityLabel: String {
        guard let avg = avgMs else { return "不可达" }
        if avg < 30 { return "极佳" }
        if avg < 80 { return "良好" }
        if avg < 180 { return "一般" }
        return "偏高"
    }
}

enum TftWiFiLinkState: Equatable {
    case idle
    case checking(String)
    case connected(ssid: String, host: String, report: TftWiFiLatencyReport?)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct AlertState: Identifiable {
    struct Action {
        let label: String
        let run: () -> Void
    }

    let id = UUID()
    let title: String
    let message: String
    var action: Action? = nil
}

struct TftHotspotRecovery: Identifiable {
    let id = UUID()
    let hotspot: TftWiFiInfo
    let failureMessage: String
    let localNetworkDenied: Bool
    let onContinue: (TftWiFiNetwork.HotspotVerification) -> Void
    let onUseBluetooth: (() -> Void)?

    init(hotspot: TftWiFiInfo, error: Error,
         onContinue: @escaping (TftWiFiNetwork.HotspotVerification) -> Void, onUseBluetooth: (() -> Void)? = nil) {
        self.hotspot = hotspot
        failureMessage = error.localizedDescription
        if case .localNetworkDenied? = error as? TftWiFiOTAClient.ConnectionError {
            localNetworkDenied = true
        } else {
            localNetworkDenied = false
        }
        self.onContinue = onContinue
        self.onUseBluetooth = onUseBluetooth
    }
}

struct ManualTftHotspot {
    let info: TftWiFiInfo
    let verification: TftWiFiNetwork.HotspotVerification

    var mode: TftWiFiNetwork.JoinMode { .manual(verification) }
}

@MainActor
final class AppModel: ObservableObject {
    // 连接状态
    @Published var status = "等待扫描"
    @Published var deviceTitle = "未连接"
    @Published var deviceMeta = "点击「扫描车辆」查找附近的九号仪表"
    @Published var connected = false
    @Published var authenticated = false {
        didSet {
            if !authenticated {
                lowBatteryOverride = nil
                pendingBatteryOverride = nil
            }
        }
    }
    // 仅绑定本次认证的车辆，不持久化，也不随断点记录恢复。
    @Published private var lowBatteryOverride: VehicleSession?
    private var pendingBatteryOverride: UUID?

    var batteryProtection: WriteBatteryProtection {
        guard let session = vehicleSession, lowBatteryOverride == session else { return .enabled }
        return .disabled
    }

    func requestBatteryProtection(_ enabled: Bool) {
        guard isOperationIdle, confirm == nil, let session = vehicleSession else { return }
        if enabled {
            pendingBatteryOverride = nil
            lowBatteryOverride = nil
            appendLog("[电量] 已恢复低电量保护")
            return
        }
        guard batteryProtection == .enabled else { return }
        let request = UUID()
        pendingBatteryOverride = request
        confirm = ConfirmState(
            title: "本次连接关闭低电量保护？",
            message: "即使车辆报告 0% 到 \(FirmwareWriteBattery.cutoff)%，也可写入 DIS、TFT、电池档位和诊断寄存器。计量模块电量未知时也可设置档位。仍须读到有效的车辆电量。\n\n写入时断电可能导致仪表无法启动。请先核实实际电量。断开连接后自动恢复保护。",
            confirmLabel: "仅本次连接关闭", destructive: true,
            onConfirm: { [weak self] in
                guard let self, self.pendingBatteryOverride == request else { return }
                self.pendingBatteryOverride = nil
                guard self.isOperationIdle, self.vehicleSession == session else { return }
                self.lowBatteryOverride = session
                self.appendLog("[电量] 用户已关闭本次连接的低电量保护，仍检查车辆电量读数是否有效")
            },
            onCancel: { [weak self] in
                guard self?.pendingBatteryOverride == request else { return }
                self?.pendingBatteryOverride = nil
            }
        )
    }

    @Published var batteryProfile = BatteryProfileState()
    @Published var diagnosticReply = ""
    @Published var diagnosticStatus = ""
    #if THEME_STORE
    @Published var postFlash: PostFlashStatus?
    var postFlashTask: Task<Void, Never>?
    #else
    private func cancelPostFlash(clear: Bool) {}
    #endif
    private var sessionTask: Task<Void, Never>?
    private var displayRestore = DisplayRestore()
    var vehicleSession: VehicleSession? {
        guard authenticated, connected, let connectedDeviceID, let identity else { return nil }
        return VehicleSession(deviceID: connectedDeviceID, serial: identity.serial, generation: connectionGeneration)
    }
    @Published var bluetoothState: CBManagerState = .unknown

    // 扫描
    @Published var hits: [ScanHit] = []
    @Published var fastDISRequested = false
    var disStandardOnly: Bool { profile == .f90m || VehicleModelCatalog.isF90mSerial(identity?.serial) }
    @Published var scanning = false
    @Published var nameOverride = ""
    @Published var showScanSheet = false
    @Published var showDisclaimer = false

    // 车辆
    @Published var identity: VehicleIdentity?
    @Published var hasSavedKey = false
    @Published var savedKeys: [SavedKey] = []
    @Published var throttle: ThrottleLighting.Settings = .default
    @Published var throttleInputs: ThrottleLighting.Inputs?
    @Published var throttleLoaded = false
    @Published var throttleBusy = false
    @Published var lighting: LightingProtocol.Settings = LightingProtocol.defaults
    @Published var lightingLoaded = false
    private var lightingBaseline: LightingProtocol.Settings?
    @Published var pBreathe = (r: 255, g: 105, b: 180)
    @Published var powerSample: PowerDiagnostic.Sample?
    @Published var powerPeak: PowerPeak.Snapshot?
    @Published private(set) var powerPolling: PowerPolling?
    @Published private(set) var powerPollingError: String?
    @Published private(set) var displayCapEnabled: Bool?
    @Published var extraBusy = false
    @Published private(set) var mz3SpeedDisplay: Mz3SpeedDisplay?
    @Published var lastDeviceID: UUID?
    @Published var lastDeviceName = ""
    @Published var profile: FirmwareProfile = .untested {
        didSet {
            guard profile != oldValue else { return }
            fastDISRequested = false
            cancelHotspotPreparation()
            writeRequestID = UUID()
            stopPowerPolling()
            displayCapEnabled = nil
            tftHotspotRecovery = nil
            tftWiFiLinkState = .idle
        }
    }

    // 固件
    @Published var customDIS: CustomFirmware?
    @Published var customTFT: CustomFirmware? {
        didSet { cancelHotspotPreparation() }
    }
    @Published var tftWriteTransport: TftWriteTransport = .wifi
    @Published var tftHotspotRecovery: TftHotspotRecovery?
    @Published var tftWiFiLinkState: TftWiFiLinkState = .idle
    private var afterTftDismissal: (() -> Void)?
    #if THEME_STORE
    var awaitingThemeRetry = false
    #endif
    @Published private(set) var firmwareIndex = FirmwareIndex.local()
    @Published private(set) var firmwareUpdates: [FirmwareUpdate] = []
    private var nextFirmwareCheck: Date = .distantPast
    @Published private(set) var firmwareDownloadID: String?
    @Published private(set) var refreshingFirmware = false
    @Published private(set) var firmwareNotice = ""
    private var requestedEntry: FirmwareEntry?
    @Published var checks: [String: String] = [:]

    // 操作
    @Published var busy = false
    @Published private(set) var preparingTFT = false
    @Published private(set) var writingFirmware = false
    let upgradeNetwork: TftUpgradeNetwork
    private var pendingHotspotConfirmation: (id: UUID, answer: CheckedContinuation<Bool, Never>)?
    @Published private(set) var interruptedWrite: FirmwareResume?
    @Published private(set) var canStopTFT = false
    private let resumeStore: FirmwareResumeStore?
    private var transferRecord: FirmwareResume?
    private var firmwareTask: Task<Void, Never>?
    private var stopPromptID: UUID?
    private var verificationID = UUID()
    private var selfTestID = UUID()
    private static var passedSelfTest: ProtocolSelfTest.Result?
    @Published var stage = ""
    @Published var progress: Double = 0
    @Published var progressDetail = ""
    @Published var otaTelemetry = OtaTelemetry()
    @Published private(set) var logLines: [String] = []
    @Published private(set) var previousLogLines: [String] = []
    private let logStore: SessionLogStore?
    @Published var confirm: ConfirmState?
    @Published var alert: AlertState?
    @Published var lastRGB = Color(red: 1.0, green: 0.25, blue: 0.63)
    @Published var rgbForceWhiteChannel = true
    @Published var rgbUseResponseWrite = true
    @Published var appearance: AppearanceMode = .light
    @Published var selfTestLines: [String] = []
    private var otaStartedAt = Date()
    private var otaLastAt: Date?
    private var otaLastPacket = 0
    private var otaMsPerPacket: Double = 0
    private var disProgressPlan: DisOtaPlan?
    private var otaLastUiUpdate: TimeInterval = 0
    @Published var selfTestOK: Bool?

    let client: VehicleBLEClient
    let keyStore = PairingKeyStore()
    var connectedDeviceID: UUID?
    var connectionGeneration = UUID()
    private var writeRequestID = UUID()
    private var powerPollingTask: Task<Void, Never>?

    private let disclaimerKey = "ninebot.disclaimer.accepted.v1"

    init(logStore: SessionLogStore? = nil, resumeStore: FirmwareResumeStore? = nil,
         upgradeNetwork: TftUpgradeNetwork = TftUpgradeNetwork()) {
        self.upgradeNetwork = upgradeNetwork
        self.resumeStore = resumeStore
        self.logStore = logStore
        let defaults = UserDefaults.standard
        let lastID = defaults.string(forKey: "ninebot.lastDeviceID").flatMap(UUID.init(uuidString:))
        let lastName = defaults.string(forKey: "ninebot.lastDeviceName") ?? ""
        client = VehicleBLEClient(lastVehicleID: lastID, lastVehicleName: lastName)
        lastDeviceID = lastID
        lastDeviceName = lastName
        previousLogLines = logStore?.takePrevious() ?? []
        showDisclaimer = !defaults.bool(forKey: disclaimerKey)
        client.onStatus = { [weak self] text in
            guard let self, self.status != text else { return }
            self.status = text
        }
        client.onLog = { [weak self] text in self?.appendBLELog(text) }
        client.onRestoredConnection = { [weak self] id, name in
            guard let self, self.connectedDeviceID == nil else { return }
            self.connectedDeviceID = id
            self.deviceTitle = VehicleModelCatalog.displayName(name) ?? (name.isEmpty ? "Ninebot 车辆" : name)
            self.deviceMeta = "正在恢复上次车辆的蓝牙连接"
            self.status = "正在恢复蓝牙连接…"
        }
        client.onIdentity = { [weak self] id, identity, generation in
            guard let self, self.connectedDeviceID == id else { return }
            if self.identity != nil && (self.connectionGeneration != generation || self.identity?.serial != identity.serial) {
                self.resetConnection()
                self.connectedDeviceID = id
            }
            self.connectionGeneration = generation
            self.handleIdentity(identity)
        }
        client.onAuthenticated = { [weak self] generation in
            guard let self, self.connected, self.connectionGeneration == generation else { return }
            self.authenticated = true
            self.appendLog("[AUTH] Encryption2 认证成功")
            self.refreshInterruptedWrite()
            self.startSessionTasks()
        }
        client.onDisconnected = { [weak self] id, reason in
            guard let self, self.connectedDeviceID == id else { return }
            self.resetConnection()
            self.status = reason
            self.deviceMeta = "连接已断开"
            self.appendLog("[BLE] \(reason)")
        }
        client.onScanUpdate = { [weak self] hits in
            self?.hits = hits
        }
        client.onScanFinished = { [weak self] in
            guard let self else { return }
            self.scanning = false
            // The sheet is presented at scan start. Respect a dismissal during scanning.
        }
        client.onBluetoothState = { [weak self] state in
            self?.bluetoothState = state
            if state == .poweredOn, !(self?.scanning ?? false) {
                self?.status = "蓝牙已就绪，可以扫描车辆"
            }
        }
        if let saved = UserDefaults.standard.string(forKey: "ninebot.appearance"),
           let mode = AppearanceMode(rawValue: saved) {
            appearance = mode
        }
        if let saved = UserDefaults.standard.string(forKey: "ninebot.profile"),
           let value = FirmwareProfile.restoring(saved) {
            profile = value
        }
        refreshSavedKeys()
        runSelfTest()
    }

    // MARK: - 扫描与连接

    func acceptDisclaimer() {
        UserDefaults.standard.set(true, forKey: disclaimerKey)
        showDisclaimer = false
    }

    func startScan(unfiltered: Bool? = nil) {
        guard isOperationIdle, !scanning else { return }
        showScanSheet = true
        cancelPostFlash(clear: true)
        let unfiltered = unfiltered ?? UserDefaults.standard.bool(forKey: "ninebot.scanUnfiltered")
        scanning = true
        hits = []
        status = unfiltered ? "无过滤扫描中…" : "扫描中，请让车辆仪表保持通电…"
        client.startScan(unfiltered: unfiltered)
    }

    func showScanner() {
        guard !busy else { return }
        cancelPostFlash(clear: true)
        showScanSheet = true
    }

    func reconnectLast() {
        guard !busy else { return }
        cancelPostFlash(clear: true)
        guard let id = lastDeviceID, !lastDeviceName.isEmpty else {
            alert = AlertState(title: "没有可重连的设备", message: "先扫描连接一次，之后就可以绕过扫描直连。")
            return
        }
        showScanSheet = false
        guard connectedDeviceID != id else { return }
        resetConnection()
        connectedDeviceID = id
        deviceTitle = VehicleModelCatalog.displayName(lastDeviceName) ?? lastDeviceName
        deviceMeta = "\(lastDeviceName) · 正在直连"
        status = "正在直连上次的设备…"
        appendLog("[BLE] 直连 \(lastDeviceName) (\(id.uuidString.prefix(8)))")
        client.connectKnown(id: id, name: lastDeviceName)
    }

    func connect(_ hit: ScanHit) {
        guard !busy else { return }
        cancelPostFlash(clear: true)
        showScanSheet = false
        guard connectedDeviceID != hit.id else { return }
        resetConnection()
        connectedDeviceID = hit.id
        let override = nameOverride.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let target = override.isEmpty ? hit : ScanHit(
            id: hit.id,
            peripheral: hit.peripheral,
            name: override,
            rssi: hit.rssi,
            manufacturerIds: hit.manufacturerIds
        )
        lastDeviceID = hit.id
        lastDeviceName = target.name
        UserDefaults.standard.set(hit.id.uuidString, forKey: "ninebot.lastDeviceID")
        UserDefaults.standard.set(target.name, forKey: "ninebot.lastDeviceName")
        deviceTitle = VehicleModelCatalog.displayName(target.name) ?? (target.name.isEmpty ? "Ninebot 车辆" : target.name)
        deviceMeta = "\(VehicleModelCatalog.visibleDeviceName(target.name)) · 正在连接"
        status = "正在连接…"
        appendLog("[BLE] 连接 \(VehicleModelCatalog.visibleDeviceName(target.name)) (\(target.shortIdentifier))")
        client.connect(target)
    }

    func disconnect() {
        guard !busy else { return }
        cancelPostFlash(clear: true)
        client.disconnect()
        resetConnection()
        deviceTitle = "未连接"
        deviceMeta = "点击「扫描车辆」查找附近的九号仪表"
        status = "已断开"
    }

    private func resetConnection() {
        fastDISRequested = false
        cancelHotspotPreparation()
        sessionTask?.cancel()
        sessionTask = nil
        batteryProfile = BatteryProfileState()
        diagnosticReply = ""
        diagnosticStatus = ""
        confirm = nil
        connectedDeviceID = nil
        connectionGeneration = UUID()
        tftHotspotRecovery = nil
        tftWiFiLinkState = .idle
        #if THEME_STORE
        awaitingThemeRetry = false
        #endif
        connected = false
        authenticated = false
        interruptedWrite = nil
        identity = nil
        mz3SpeedDisplay = nil
        displayCapEnabled = nil
        lightingLoaded = false
        lightingBaseline = nil
        lighting = LightingProtocol.defaults
        stopPowerPolling()
        powerSample = nil
        powerPeak = nil
        throttleLoaded = false
        throttleInputs = nil
        hasSavedKey = false
    }

    private func handleIdentity(_ identity: VehicleIdentity) {
        fastDISRequested = false
        self.identity = identity
        connected = true
        hasSavedKey = connectedDeviceID.flatMap { keyStore.load(for: $0) } != nil
        deviceMeta = "\(VehicleModelCatalog.visibleDeviceName(identity.serial)) · \(identity.savedKey ? "车辆已保存密钥" : "车辆未保存密钥")"
        deviceTitle = VehicleModelCatalog.displayName(identity.serial)
            ?? VehicleModelCatalog.scanLabel(identity.serial) ?? "未知车型"
        autoSelectProfile(for: identity.serial)
        appendLog("[ID] SN=\(identity.maskedSerial) savedKey=\(identity.savedKey) 认证参数长度 \(identity.authParameter.count)")
        status = identity.savedKey ? "已读取车辆身份，可使用已保存密钥登录" : "已读取车辆身份，需要临时配对"
        // 不自动登录：车端可能已换密钥，自动发 0x5D 会占住请求槽，
        // 还会把连接拖到车端主动断开，导致来不及配对。
    }

    private func autoSelectProfile(for serial: String) {
        let code = VehicleModelCatalog.normalize(serial).prefix(4)
        // 2PDA 由两款车型共用，保留用户手选。
        guard code != "2PDA", let target = VehicleModelCatalog.firmwareProfiles(for: serial).first,
              target != profile else { return }
        profile = target
        persistProfile()
        appendLog("[MODEL] 根据 \(VehicleModelCatalog.scanLabel(serial) ?? String(code)) 自动切换方案：\(target.rawValue)")
    }

    // MARK: - 认证

    deinit {
        sessionTask?.cancel()
        #if THEME_STORE
        postFlashTask?.cancel()
        #endif
    }

    private func startSessionTasks() {
        sessionTask?.cancel()
        guard let session = vehicleSession else { return }
        sessionTask = Task { [weak self] in
            if self?.canUseMzMixControls == true {
                // 认证回调可能早于登录任务释放请求队列。
                while self?.vehicleSession == session && self?.canRunMaintenance != true {
                    do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
                }
                guard !Task.isCancelled, self?.vehicleSession == session else { return }
                await self?.probeLighting(session)
                guard !Task.isCancelled, self?.vehicleSession == session else { return }
                await self?.restoreDisplayIfSupported(session)
            }
            while !Task.isCancelled && self?.vehicleSession == session {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                guard !Task.isCancelled, self?.vehicleSession == session else { return }
                await self?.keepAlive(session)
            }
        }
    }

    var canRunMaintenance: Bool {
        #if THEME_STORE
        if awaitingThemeRetry || postFlash?.pending == true { return false }
        #endif
        return vehicleSession != nil && isOperationIdle && confirm == nil && tftHotspotRecovery == nil
            && afterTftDismissal == nil
    }

    private func keepAlive(_ session: VehicleSession) async {
        guard canRunMaintenance, session == vehicleSession else { return }
        extraBusy = true
        defer { extraBusy = false }
        // 不支持功率峰值的仪表可能不回应。保活超时不应断开连接或取消用户的操作。
        _ = try? await client.sendDiagnostic(PowerPeak.readRequest(), session: session,
                                             timeout: 2, matches: { PowerPeak.isReply($0) })
    }

    private func probeLighting(_ session: VehicleSession) async {
        guard canRunMaintenance, vehicleSession == session, canUseMzMixControls,
              !lightingLoaded else { return }
        extraBusy = true
        defer { extraBusy = false }
        do {
            let reply = try await client.sendDiagnostic(LightingProtocol.readRequest(), session: session,
                                                         timeout: 2, matches: { LightingProtocol.isReply($0) })
            guard !Task.isCancelled, vehicleSession == session, canUseMzMixControls else { return }
            let settings = try LightingProtocol.settings(from: reply)
            acceptLighting(settings)
            appendLog("[EBS] 已读取灯效设置，协议版本 \(settings.protocolVersion)")
        } catch {
            guard !Task.isCancelled, vehicleSession == session else { return }
            appendLog("[EBS] 未检测到灯效协议，可手动读取")
        }
    }

    private func restoreDisplayIfSupported(_ session: VehicleSession) async {
        guard canRunMaintenance, vehicleSession == session, displayRestore.consume(for: session),
              canUseMzMixControls, selfTestOK == true else { return }
        extraBusy = true
        defer { extraBusy = false }
        do {
            // 先读取并验证协议版本。不支持的原厂仪表不会收到设置命令。
            let reply = try await client.sendDiagnostic(DisplayCap.readRequest(), session: session,
                                                         timeout: 2, matches: DisplayCap.isReply)
            let enabled = try DisplayCap.enabled(from: reply)
            guard !Task.isCancelled, vehicleSession == session, canUseMzMixControls else { return }
            let state = enabled ? true : try await client.setDisplayCap(true, for: session)
            guard !Task.isCancelled, vehicleSession == session else { return }
            displayCapEnabled = state
            appendLog("[F7] 已确认表显修复开启")
        } catch {
            guard vehicleSession == session, !Task.isCancelled else { return }
            appendLog("[F7] 未确认表显修复状态，请手动读取。\(error.localizedDescription)")
        }
    }

    func loginWithSavedKey() {
        guard isOperationIdle else { return }
        cancelPostFlash(clear: true)
        guard identity != nil, let device = connectedDeviceID else { return }
        let generation = connectionGeneration
        guard connected else {
            alert = AlertState(title: "连接已断开", message: "请重新连接车辆后再认证。")
            return
        }
        guard let key = keyStore.load(for: device) else {
            alert = AlertState(title: "没有本机密钥", message: "这台手机没有保存该车辆的 BLE 密钥，请先执行临时配对。")
            return
        }
        busy = true
        client.cancelPendingRequest()
        status = "正在使用本机保存的密钥认证…"
        Task {
            defer { busy = false }
            do {
                try await client.login(key: key)
                guard generation == connectionGeneration, connectedDeviceID == device else { return }
                keyStore.touch(for: device)
                refreshSavedKeys()
                authenticated = true
                status = "认证成功，可以执行固件操作"
                appendLog("[AUTH] 使用本机密钥完成认证")
            } catch {
                guard generation == connectionGeneration else { return }
                authenticated = false
                sessionTask?.cancel()
                status = error.localizedDescription
                appendLog("[AUTH] 失败：\(error.localizedDescription)")
                alert = AlertState(
                    title: "认证失败",
                    message: error.localizedDescription + "\n\n如果反复失败：点「删除本机密钥」，再点「临时配对」，60 秒内按车上的按键。"
                )
            }
        }
    }

    func pair() {
        guard identity != nil, isOperationIdle else { return }
        cancelPostFlash(clear: true)
        confirm = ConfirmState(
            title: "确认临时配对",
            message: "配对会更新车辆保存的 BLE 密钥，需要在 60 秒内按下车辆按键确认。成功后密钥保存在本机 Keychain。",
            confirmLabel: "开始配对",
            destructive: false,
            onConfirm: { [weak self] in self?.executePairing() }
        )
    }

    private func executePairing() {
        guard connected, isOperationIdle else { return }
        guard let device = connectedDeviceID, let identity else { return }
        let generation = connectionGeneration
        busy = true
        status = "正在准备临时配对…"
        Task {
            let screen = ScreenAwake()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            defer {
                busy = false
                screen.release()
            }
            do {
                let key = try await client.pair()
                guard generation == connectionGeneration, connectedDeviceID == device else { return }
                keyStore.save(key, name: deviceTitle, serial: identity.serial, for: device)
                refreshSavedKeys()
                hasSavedKey = true
                authenticated = true
                status = "配对成功，密钥已保存到 Keychain"
                appendLog("[PAIR] 临时配对成功，密钥已写入 Keychain")
                alert = AlertState(title: "配对成功", message: "车辆密钥已保存。下次连接后，点「使用本机密钥登录」完成认证。")
            } catch {
                guard generation == connectionGeneration, connectedDeviceID == device else { return }
                status = error.localizedDescription
                appendLog("[PAIR] 失败：\(error.localizedDescription)")
                alert = AlertState(title: "配对失败", message: error.localizedDescription)
            }
        }
    }

    func forgetKey() {
        guard let device = connectedDeviceID else { return }
        cancelPostFlash(clear: true)
        keyStore.delete(for: device)
        hasSavedKey = false
        refreshSavedKeys()
        appendLog("[KEY] 已删除本机保存的配对密钥")
    }

    func refreshSavedKeys() {
        savedKeys = keyStore.all()
    }

    func deleteSavedKey(_ key: SavedKey) {
        cancelPostFlash(clear: true)
        keyStore.delete(for: key.id)
        if key.id == connectedDeviceID { hasSavedKey = false }
        refreshSavedKeys()
    }

    func deleteAllSavedKeys() {
        cancelPostFlash(clear: true)
        keyStore.deleteAll()
        hasSavedKey = false
        refreshSavedKeys()
    }

    // MARK: - 固件

    func persistAppearance() {
        UserDefaults.standard.set(appearance.rawValue, forKey: "ninebot.appearance")
    }

    func persistProfile() {
        UserDefaults.standard.set(profile.rawValue, forKey: "ninebot.profile")
    }

    var firmwareEntries: [FirmwareEntry] { firmwareIndex.entries(for: profile) }

    var canManageFirmware: Bool {
        isOperationIdle && confirm == nil && tftHotspotRecovery == nil &&
            firmwareDownloadID == nil && !refreshingFirmware
    }

    func firmwareState(_ entry: FirmwareEntry) -> String {
        checks[entry.sha256] ?? (FirmwareFiles.contains(entry.asset) ? "校验中…" : "未下载")
    }

    func pendingUpdate(for entry: FirmwareEntry) -> FirmwareUpdate? {
        firmwareUpdates.first { $0.target == entry }
    }

    /// When a former current release has its own history row, only that row
    /// may delete it. A same-version replacement has no separate row.
    func cachedDownload(for entry: FirmwareEntry) -> FirmwareDownload? {
        if let update = pendingUpdate(for: entry) {
            let old = update.downloaded
            return firmwareEntries.contains { $0.sha256 == old.sha256 } ? nil : old
        }
        return FirmwareFiles.hasCached(sha256: entry.sha256) ? FirmwareDownload(entry) : nil
    }

    func verifyProfile(force: Bool = false, installed: FirmwareEntry? = nil) {
        firmwareUpdates = FirmwareFiles.downloads.updates(in: firmwareIndex, preferredProfile: profile, installed: installed)
        let profile = self.profile
        let entries = firmwareEntries
        let request = UUID()
        verificationID = request
        checks = [:]
        for item in entries where FirmwareFiles.contains(item.asset) {
            checks[item.sha256] = "校验中…"
            if item.writeKind?.bundledAsset(for: profile)?.sha256 == item.sha256 {
                checks[item.file] = "校验中…"
            }
        }
        Task {
            let results = await Task.detached(priority: .utility) { () -> [String: String] in
                var output: [String: String] = [:]
                for item in entries where FirmwareFiles.contains(item.asset) {
                    do {
                        try FirmwareCatalog.validate(item.asset)
                        output[item.sha256] = "OK"
                    } catch {
                        output[item.sha256] = "校验失败"
                    }
                    if item.writeKind?.bundledAsset(for: profile)?.sha256 == item.sha256 {
                        output[item.file] = output[item.sha256]
                    }
                }
                return output
            }.value
            guard self.profile == profile, self.verificationID == request else { return }
            self.checks = results
        }
    }

    @discardableResult
    func refreshFirmwareIndex(automatic: Bool = false) async -> Bool {
        guard canManageFirmware, !automatic || Date() >= nextFirmwareCheck else { return false }
        nextFirmwareCheck = Date().addingTimeInterval(60)
        refreshingFirmware = true
        defer { refreshingFirmware = false }
        do {
            let data = try await FirmwareDownloadClient.index()
            let index = try FirmwareIndex.decode(data, current: firmwareIndex)
            guard isOperationIdle, confirm == nil, tftHotspotRecovery == nil else { return false }
            if index != firmwareIndex {
                try FirmwareFiles.saveIndex(data)
                firmwareIndex = index
                verifyProfile()
            }
            nextFirmwareCheck = Date().addingTimeInterval(15 * 60)
            firmwareNotice = "目录已更新 · \(Date().formatted(date: .omitted, time: .shortened))"
            return true
        } catch {
            firmwareNotice = firmwareIndex.entries.isEmpty ? "目录不可用，请联网刷新" : "刷新失败，使用本地目录"
            return false
        }
    }

    func downloadFirmware(_ entry: FirmwareEntry) {
        guard canManageFirmware, firmwareEntries.contains(entry) else { return }
        if let update = pendingUpdate(for: entry) {
            requestFirmwareUpdate(update)
        } else {
            startDownload(entry, replacing: nil)
        }
    }

    func updateFirmware(_ old: FirmwareEntry) {
        guard canManageFirmware, firmwareEntries.contains(old) else { return }
        if let update = pendingUpdate(for: old) ?? firmwareUpdates.first(where: {
            $0.downloaded.sha256 == old.sha256 && $0.downloaded.profile == old.profile
        }) {
            requestFirmwareUpdate(update)
            return
        }
        guard FirmwareFiles.contains(old.asset) else { return }
        Task { [weak self] in
            guard let self, await self.refreshFirmwareIndex() else { return }
            guard self.canManageFirmware, self.profile.rawValue == old.profile,
                  let next = self.firmwareIndex.updateTarget(for: old), FirmwareFiles.contains(old.asset) else { return }
            if next.sha256 == old.sha256 {
                if self.firmwareState(old) == "OK" {
                    self.firmwareNotice = "已是最新版本"
                } else {
                    self.startDownload(next, replacing: nil)
                }
            } else if FirmwareFiles.hasCached(sha256: next.sha256) {
                self.firmwareNotice = "新版本已下载"
            } else {
                self.requestFirmwareUpdate(FirmwareUpdate(downloaded: FirmwareDownload(old, pinHistory: false), target: next))
            }
        }
    }

    // Both the home notice and a swipe update only the cache. A home action
    // never changes the selected vehicle or creates a write request.
    private func canUpdate(_ update: FirmwareUpdate) -> Bool {
        canManageFirmware && update.target.isVisible &&
            firmwareIndex.updateTarget(for: update.downloaded) == update.target &&
            FirmwareFiles.hasCached(sha256: update.downloaded.sha256) &&
            !FirmwareFiles.hasCached(sha256: update.target.sha256)
    }

    func requestFirmwareUpdate(_ update: FirmwareUpdate) {
        guard canUpdate(update) else { return }
        let next = update.target
        let detail = sharesFirmware(update.downloaded)
            ? "旧文件仍供其他车型使用，将保留在本机。"
            : "新文件校验通过后才移除旧文件。"
        confirm = ConfirmState(title: "更新\(update.board)固件？",
            message: "\(update.title)\n\(update.change)\n\n\(detail)只更新本机文件，不会写入车辆。",
            confirmLabel: "下载更新", destructive: false, onConfirm: { [weak self] in
                guard let self else { return }
                self.confirm = nil
                guard self.canUpdate(update) else { return }
                self.startDownload(next, replacing: update.downloaded)
            }, onCancel: { [weak self] in self?.confirm = nil })
    }

    private func sharesFirmware(_ old: FirmwareDownload) -> Bool {
        firmwareIndex.entries.contains {
            $0.sha256 == old.sha256 && ($0.profile != old.profile || $0.kind != old.kind || $0.version != old.version)
        }
    }

    private func startDownload(_ entry: FirmwareEntry, replacing old: FirmwareDownload?) {
        firmwareDownloadID = entry.id
        firmwareNotice = "正在下载并校验固件…"
        Task {
            var installed: FirmwareEntry?
            defer { firmwareDownloadID = nil; verifyProfile(installed: installed) }
            do {
                let source = entry.source
                let bytes = try await FirmwareDownloadClient.file(revision: entry.revision, path: entry.path,
                                                                  size: source.size, sha256: source.sha256)
                try await Task.detached(priority: .userInitiated) {
                    try FirmwareFiles.install(entry, from: bytes)
                }.value
                installed = entry
                firmwareNotice = "已校验，可离线使用"
                if let old, old.sha256 != entry.sha256, isOperationIdle, confirm == nil,
                   tftHotspotRecovery == nil, !sharesFirmware(old) {
                    do { try FirmwareFiles.removeCached(sha256: old.sha256) }
                    catch { firmwareNotice = "新版已校验，旧文件清理失败" }
                }
            } catch {
                firmwareNotice = "下载或保存失败，请重试"
                alert = AlertState(title: "固件未更新", message: "\(entry.displayName)\n\(error.localizedDescription)")
            }
        }
    }

    func removeFirmware(_ entry: FirmwareEntry) {
        guard canManageFirmware, firmwareEntries.contains(entry) else { return }
        guard let local = cachedDownload(for: entry) else { return }
        let file: String
        if local.sha256 == entry.sha256 {
            file = entry.displayName
        } else {
            let name = local.version == entry.version ? entry.displayName : entry.profile + " · " + (entry.isTFT ? "TFT" : "DIS")
            let version = local.version.isEmpty || name.contains(local.version) ? "" : " v" + local.version
            file = "\(name)\(version)\n本机 SHA-256 \(local.sha256.prefix(8))"
        }
        let detail = sharesFirmware(local) ? "其他共用此文件的车型也需要重新下载。" : "需要时可重新下载。"
        confirm = ConfirmState(title: "删除已下载的固件？",
            message: "\(file)\n\n只删除本机文件，不影响车辆。\n\(detail)",
            confirmLabel: "删除", destructive: true, onConfirm: { [weak self] in
                guard let self else { return }
                self.confirm = nil
                guard self.canManageFirmware, self.firmwareEntries.contains(entry),
                      self.cachedDownload(for: entry) == local else { return }
                do {
                    try FirmwareFiles.removeCached(sha256: local.sha256)
                    self.firmwareNotice = "已删除本机文件"
                    self.verifyProfile()
                } catch {
                    self.alert = AlertState(title: "删除失败", message: error.localizedDescription)
                }
            }, onCancel: { [weak self] in self?.confirm = nil })
    }

    func checkTftWiFiConnection() {
        checkTftWiFiConnection(generation: connectionGeneration, manualHotspot: nil)
    }

    private func checkTftWiFiConnection(generation: UUID, manualHotspot: ManualTftHotspot?) {
        guard connected, authenticated, connectionGeneration == generation, !busy, !extraBusy, !throttleBusy else { return }
        extraBusy = true
        tftWiFiLinkState = .checking("正在检查仪表 TCP 连接…")
        status = "正在检查 TFT Wi-Fi 连接…"
        appendLog("[TFT Wi-Fi] 开始检查 TCP 连接")
        Task { [self] in
            defer {
                if connectionGeneration == generation, case .checking = tftWiFiLinkState {
                    tftWiFiLinkState = .idle
                }
                extraBusy = false
            }
            var recoveryHotspot = manualHotspot?.info
            let log: (String) -> Void = { [weak self] text in
                Task { @MainActor in
                    guard let self, self.connectionGeneration == generation else { return }
                    self.appendLog("[TFT Wi-Fi] \(text)")
                }
            }
            do {
                let hotspot: TftWiFiInfo
                let mode = manualHotspot?.mode ?? .automatic
                if let manualHotspot {
                    hotspot = manualHotspot.info
                } else {
                    hotspot = try await client.readTftWiFiInfo(onStage: log)
                    recoveryHotspot = hotspot
                }
                guard connected, authenticated, connectionGeneration == generation else { return }
                var elapsed = 0
                try await TftWiFiNetwork.withHotspot(hotspot, mode: mode, onStage: log) {
                    guard self.connected, self.authenticated, self.connectionGeneration == generation else {
                        throw BLEError.message("蓝牙连接已改变，请重新认证后再检查")
                    }
                    let start = ProcessInfo.processInfo.systemUptime
                    try await TftWiFiOTAClient().testConnection(host: hotspot.host, onStage: log)
                    elapsed = max(1, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
                    try await TftWiFiNetwork.verifyCurrentHotspot(hotspot, allowing: mode.verification)
                }
                guard connected, authenticated, connectionGeneration == generation else { return }
                let report = TftWiFiLatencyReport(ssid: hotspot.ssid, host: hotspot.host, port: Int(TftWiFiOta.tcpPort),
                    samples: [elapsed], attempts: 1, testedAt: Date())
                tftWiFiLinkState = .connected(ssid: hotspot.ssid, host: hotspot.host, report: report)
                status = "TFT Wi-Fi TCP 已连通。未发送固件。"
                appendLog("[TFT Wi-Fi] \(status)")
                alert = AlertState(title: "TFT TCP 端口可达", message: status)
            } catch {
                guard !(error is CancellationError), connected, authenticated, connectionGeneration == generation else { return }
                status = error.localizedDescription
                tftWiFiLinkState = .failed(status)
                appendLog("[TFT Wi-Fi] 检查失败：\(status)")
                if let hotspot = recoveryHotspot {
                    tftHotspotRecovery = TftHotspotRecovery(hotspot: hotspot, error: error, onContinue: { [weak self] verification in
                        guard let self else { return }
                        self.tftHotspotRecovery = nil
                        self.checkTftWiFiConnection(generation: generation,
                                                    manualHotspot: ManualTftHotspot(info: hotspot, verification: verification))
                    })
                } else {
                    alert = AlertState(title: "TFT Wi-Fi 检查失败", message: status)
                }
            }
        }
    }

    private func refreshInterruptedWrite() {
        interruptedWrite = vehicleSession.flatMap { resumeStore?.load(for: $0.serial) }
    }

    func dismissInterruptedWrite() {
        guard isOperationIdle, let session = vehicleSession else { return }
        resumeStore?.remove(for: session.serial)
        interruptedWrite = nil
    }

    func reviewInterruptedWrite() {
        guard isOperationIdle, confirm == nil, let session = vehicleSession,
              let record = interruptedWrite, let target = record.profile,
              resumeStore?.load(for: session.serial) == record else { return }
        let entry = firmwareIndex.entries(for: target).first {
            $0.writeKind == record.kind && $0.sha256 == record.sha256
        }
        guard record.isCustom ? record.matches(customDIS: customDIS, customTFT: customTFT) : entry != nil else {
            alert = AlertState(title: "请核对上次的固件", message: record.isCustom
                ? "请重新选择上次的同一份 BIN。SHA-256 应为 \(record.sha256)。"
                : "目录中的固件已变化。请忽略这条记录，重新选择并核对固件。")
            return
        }
        // 继续仍须重新核对通道、车辆、固件和电量，并由用户确认升级。
        selectFirmwareProfile(target)
        requestWrite(record.kind, transport: record.transport, entry: entry)
    }

    func confirmStopTFT() {
        guard canStopTFT, let task = firmwareTask else { return }
        alert = AlertState(title: "停止 TFT 写入？",
                           message: "停止后请保持车辆供电，重新连接并认证，再核对同一份固件。中断升级可能导致仪表无法正常使用。",
                           action: .init(label: "停止写入") { [weak self] in
            guard let self, self.canStopTFT, self.firmwareTask == task else { return }
            self.canStopTFT = false
            self.stage = "正在停止 TFT 写入…"
            task.cancel()
        })
        stopPromptID = alert?.id
    }

    private func closeStopPrompt() {
        canStopTFT = false
        if let stopPromptID, alert?.id == stopPromptID { alert = nil }
        stopPromptID = nil
    }

    func requestWrite(_ kind: WriteKind, transport: TftWriteTransport? = nil, manualHotspot: ManualTftHotspot? = nil,
                      entry: FirmwareEntry? = nil) {
        let chosen = entry ?? firmwareEntries.first { $0.writeKind == kind && !$0.history }
            ?? firmwareEntries.first { $0.writeKind == kind }
        guard validateWrite(kind, entry: chosen) else { return }
        requestedEntry = chosen
        writeRequestID = UUID()
        let selection = writeSelection(for: kind)
        let tftTransport = kind.isTFT ? (transport ?? tftWriteTransport) : nil
        var request = kind.describe(profile: selection.profile,
                                    customDIS: customDIS,
                                    customTFT: customTFT)
        let alternative = selection.entry.flatMap { $0.sha256 == kind.bundledAsset(for: profile)?.sha256 ? nil : $0 }
        if let item = alternative {
            let board = item.isTFT ? "TFT（0x23）" : "DIS（0x01）"
            let note = item.isMarket ? FirmwareCatalog.market8Note(for: item.asset)
                : (profile.manualFirmwareWriteNote ?? "请确认硬件型号、版本和来源。实车兼容性待验证。")
            let source = item.thirdParty ? "第三方固件，请核实来源。\n" : ""
            request = .init(title: item.displayName, message: "\(item.file)\n\(item.size) 字节 · \(board)\nSHA-256 \(item.sha256)\n\(source)\(note)")
        }
        let transportInstructions = tftTransport.map { "\n\n\($0.instructions)" } ?? ""
        let isCustom = kind == .customDIS || kind == .customTFT
        let warning = isCustom ? nil : firmwareProfileWarning
        let targetInstructions: String
        if let item = alternative {
            targetInstructions = "请核对目标车型为【\(selection.profile.rawValue)】和所选版本。\(item.displayName)"
        } else if kind == .customDIS, customDIS?.isF2ZLighting == true {
            targetInstructions = F2ZLightingGenerator.warning
        } else if kind == .mmax2TftCardToggle262
                    || (kind == .customTFT && customTFT?.isMMAX2TftCardToggle262 == true) {
            targetInstructions = "请核对目标为 MMAX2 110P（1RDA）彩屏，将写入 TFT v2.6.2 投屏小窗开关版。"
        } else if (kind == .tftStock && selection.profile == .mmax2)
                    || (kind == .customTFT && customTFT?.isMMAX2TftStock == true) {
            targetInstructions = "请核对目标为 MMAX2 110P（1RDA）彩屏，将写入 TFT v2.6.2 原厂包。"
        } else if isCustom {
            let target = VehicleModelCatalog.displayName(selection.serial) ?? "前缀 \(connectedModelCode ?? "未知") 的车辆"
            targetInstructions = "请核对所选文件适用于【\(target)】的目标板。"
        } else {
            targetInstructions = warning ?? "请核对目标车型为【\(selection.profile.rawValue)】。"
        }
        if tftTransport == .wifi {
            // 点写入只请求连接。保留文件、车型和风险提示，到热点核对通过后再确认升级。
            let notice = selection.protection.confirmationPrefix + [request.title, request.message, targetInstructions,
                          "升级时请保持 App 在前台，保持车辆供电。写错板型或断电可能导致仪表无法启动。"]
                .joined(separator: "\n\n")
            executeWrite(kind, selection: selection, tftTransport: .wifi,
                         manualHotspot: manualHotspot, wifiNotice: notice)
            return
        }
        confirm = ConfirmState(
            title: "确认写入：\(request.title)",
            message: selection.protection.confirmationPrefix + (warning.map { $0 + "\n\n" } ?? "") + request.message + transportInstructions,
            confirmLabel: "继续",
            destructive: true,
            onConfirm: { [weak self] in
                guard let self, self.writeSelection(for: kind) == selection else { return }
                self.confirm = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    // 首次弹窗消失期间可能已换车、切换方案或发起了另一份固件的确认。
                    guard let self, self.confirm == nil, self.writeSelection(for: kind) == selection,
                          self.validateWrite(kind, entry: selection.entry) else { return }
                    self.confirm = ConfirmState(
                        title: "二次确认",
                        message: selection.protection.confirmationPrefix + "\(request.title)\n\n\(targetInstructions) 写入时保持车辆供电。写错板型或断电可能导致仪表无法启动。",
                        confirmLabel: tftTransport.map { "通过 \($0.rawValue) 写入" } ?? "确认写入",
                        destructive: true,
                        onConfirm: { [weak self] in
                            guard let self else { return }
                            self.executeWrite(kind, selection: selection, tftTransport: tftTransport)
                        }
                    )
                }
            }
        )
    }

    private struct WriteSelection: Equatable {
        let requestID: UUID
        let entry: FirmwareEntry?
        let fastDIS: Bool
        let protection: WriteBatteryProtection
        let profile: FirmwareProfile
        let deviceID: UUID?
        let connectionGeneration: UUID
        let serial: String?
        let customName: String?
        let customData: Data?
    }

    private func writeSelection(for kind: WriteKind) -> WriteSelection {
        let custom: CustomFirmware?
        switch kind {
        case .customDIS: custom = customDIS
        case .customTFT: custom = customTFT
        default: custom = nil
        }
        return WriteSelection(requestID: writeRequestID, entry: requestedEntry, fastDIS: !kind.isTFT && !disStandardOnly && fastDISRequested, protection: batteryProtection, profile: profile,
                              deviceID: connectedDeviceID, connectionGeneration: connectionGeneration,
                              serial: identity?.serial,
                              customName: custom?.name, customData: custom?.data)
    }

    private var connectedModelCode: String? {
        identity.map { String(VehicleModelCatalog.normalize($0.serial).prefix(4)) }
    }

    var firmwareProfileWarning: String? {
        guard let identity else { return nil }
        return VehicleModelCatalog.firmwareWarning(for: identity.serial, profile: profile)
    }

    var isOperationIdle: Bool {
        !busy && !extraBusy && !throttleBusy
    }

    func selectFirmwareProfile(_ target: FirmwareProfile) {
        guard isOperationIdle, profile != target else { return }
        cancelPostFlash(clear: true)
        profile = target
        persistProfile()
        appendLog("[MODEL] 手动选择方案：\(target.rawValue)")
    }

    // 可离线制作灯效包。已读取车辆身份时，生成和填入均核对车型。
    var canPrepareF2ZLighting: Bool {
        isOperationIdle && confirm == nil && profile == .f2z110max &&
            (identity == nil || connectedModelCode == "0KDK")
    }

    func acceptF2ZLighting(_ firmware: CustomFirmware) -> Bool {
        guard canPrepareF2ZLighting, let config = firmware.f2zLighting, firmware.containerChecked,
              firmware.size == 430_160, firmware.sha256 == sha256Hex(firmware.data) else { return false }
        customDIS = firmware
        status = "已填入自定义 DIS，尚未写入。请核对 0KDK 半彩屏及 DIS 2401 版本。"
        appendLog("[F2Z] 灯效包已填入 DIS · \(config.summary) · SHA-256 \(firmware.sha256)")
        return true
    }

    private var mmax2Market8Restriction: String? {
        guard connectedModelCode == "1RDA" else { return "八槽主题上传固件仅限 1RDA 的 MMAX2 110P。" }
        return profile == .mmax2 ? nil : "请先选择 MMAX2 110P 固件方案。"
    }

    private var mmax2Tft262Restriction: String? {
        guard connectedModelCode == "1RDA" else { return "TFT v2.6.2 固件仅限 1RDA 的 MMAX2 110P。" }
        return profile == .mmax2 ? nil : "请先选择 MMAX2 110P 固件方案。"
    }

    // 按钮、首次确认和真正开始写入共用同一套检查。常规方案允许手选，专用包单独核对。
    func writeRestriction(_ kind: WriteKind, entry: FirmwareEntry? = nil) -> String? {
        #if THEME_STORE
        if postFlash?.pending == true { return "请等版本核对完成，或先停止自动核对。" }
        #endif
        guard connected, authenticated, connectedDeviceID != nil, identity != nil else {
            return "请先连接车辆并完成 Encryption2 认证。"
        }
        guard selfTestOK == true else {
            return "请在「设置」中运行协议自检，全部通过后才能写入。"
        }
        if let entry, entry.writeKind != kind || !firmwareEntries.contains(entry) {
            return "当前固件与所选车型或操作不符。"
        }
        if kind == .customDIS || kind == .customTFT {
            guard let file = kind.isTFT ? customTFT : customDIS else {
                return kind.isTFT ? "请先选择自定义 TFT 文件。" : "请先选择自定义 DIS 文件。"
            }
            // Include hidden Market8 rows: renaming a downloaded file must not remove
            // its board and model checks, even on an older or standard edition.
            let indexed = firmwareIndex.entries.filter { $0.sha256 == file.sha256 }
            if let match = indexed.first, !match.isBase {
                guard match.isTFT == kind.isTFT else { return "文件与写入目标不符，请核对 DIS / TFT。" }
                if match.isMarket { return mmax2Market8Restriction }
                if !FirmwareIndex.knownHashes.contains(file.sha256) {
                    guard let route = indexed.first(where: { $0.profile == profile.rawValue })?.writeKind else {
                        return "请先选择与所选文件匹配的车型。"
                    }
                    return dedicatedRestriction(route)
                }
            }
            if file.isF2ZLighting {
                guard !kind.isTFT else { return "F2z 110 Max 灯效包不能写入 TFT。" }
                guard profile == .f2z110max, connectedModelCode == "0KDK" else {
                    return "灯效包仅限 0KDK 车辆，请核对 F2z 110 Max 方案和 DIS 2401 半彩屏。"
                }
                guard file.f2zLighting != nil, file.containerChecked, file.size == 430_160 else {
                    return "灯效包未通过校验，请重新生成。"
                }
            }
            if file.isMzMixGearPair {
                return canUseMzMixControls ? nil : "该配套包仅限 MZMIX2024（0WDA）。"
            }
            if file.isMzMixTheme {
                guard kind.isTFT else { return "所选文件为 TFT 主题，不能写入 DIS。" }
                return canUseMzMixControls ? nil : "该主题仅限 MZMIX2024（0WDA）。"
            }
            if file.market8Asset != nil {
                guard kind.isTFT else { return "八槽主题上传固件不能写入 DIS。" }
                return mmax2Market8Restriction
            }
            if file.isMMAX2Tft262 {
                guard kind.isTFT else { return "TFT v2.6.2 固件不能写入 DIS。" }
                return mmax2Tft262Restriction
            }
            if file.isMMAX2Reference {
                guard kind.isTFT else { return "所选文件为 TFT 参考包，不能写入 DIS。" }
                return connectedModelCode == "1RDA" ? nil : "参考包仅限 1RDA 的 MMAX2 110P。"
            }
            return nil
        }
        guard let asset = kind.bundledAsset(for: profile), asset.storage != .verificationOnly,
              kind.isTFT == (asset.storage == .encryptedTFT) else {
            return "当前方案没有该项可写入的固件。"
        }
        guard let selected = entry ?? firmwareEntries.first(where: { $0.writeKind == kind && !$0.history })
                ?? firmwareEntries.first(where: { $0.writeKind == kind }),
              FirmwareFiles.contains(selected.asset) else { return "请先下载固件。" }
        let status = selected.sha256 == asset.sha256 ? checks[asset.fileName] ?? checks[selected.sha256] : checks[selected.sha256]
        if let state = status, state != "OK" {
            return state == "校验中…" ? state : "文件校验失败，请重新校验。"
        }
        return dedicatedRestriction(kind)
    }

    private func dedicatedRestriction(_ kind: WriteKind) -> String? {
        if profile == .f2z110 && connectedModelCode == "0KDK" {
            return "F2z 110 Max 请选择 DIS v2401 方案。"
        }
        switch kind {
        #if THEME_STORE && !NTM_LOCAL
        case .mmax2TftMarket8_257, .mmax2TftMarket8_262:
            return mmax2Market8Restriction
        #endif
        case .tftStock where profile == .mmax2, .mmax2TftCardToggle262:
            return mmax2Tft262Restriction
        case .mmax2TftReference, .mmax2TftCardToggle:
            return connectedModelCode == "1RDA" ? nil : "参考包仅限 1RDA 的 MMAX2 110P。"
        case .disRescue:
            return "适用车型前缀待核实，暂不可写入。"
        case .lightingFirmware, .lightingFirmwareV12, .lightingFirmwareV13, .lightingFirmwareV14,
             .lightingMagicV5, .mzMixPowerPanel, .mzMixPowerPanelV17, .tftEva01, .tftEva02, .tftChiren,
             .mzMixTftRglyphV5, .mzMixTftPowerMenu18, .mzMixTftAsuka, .mzMixTftSilver, .mzMixTftHalfMenu:
            return canUseMzMixControls ? nil : "该专用包仅限 MZMIX2024（0WDA）。"
        case .mz3SpeedToggleFirmware, .mz3TftEgg:
            return canUseMz3Display ? nil : "该专用包仅限 MZ3 30（4LDA / 4LDB）。"
        default:
            return nil
        }
    }

    private func validateWrite(_ kind: WriteKind, entry: FirmwareEntry?) -> Bool {
        guard isOperationIdle else { return false }
        if let reason = writeRestriction(kind, entry: entry) {
            alert = AlertState(title: "暂时无法写入", message: reason)
            return false
        }
        return true
    }

    @discardableResult
    private func checkFirmwareWriteBattery(
        _ kind: WriteKind, selection: WriteSelection, expectedConnection: UUID? = nil
    ) async throws -> UUID {
        let currentSelection = { self.connected && self.authenticated && self.writeSelection(for: kind) == selection }
        guard currentSelection(), let deviceID = selection.deviceID else {
            throw BLEError.message("车辆或固件方案已改变，请重新确认后再写入")
        }
        let reading: (percentage: Int?, connection: UUID)
        do {
            reading = try await client.readVehicleBattery(for: deviceID, expectedConnection: expectedConnection)
        } catch {
            guard currentSelection() else {
                throw BLEError.message("车辆或固件方案已改变，请重新确认后再写入")
            }
            appendLog("[电量] 读取车辆电量失败：\(error.localizedDescription)")
            throw FirmwareWriteBattery.CheckError.unavailable
        }
        guard currentSelection() else {
            throw BLEError.message("车辆或固件方案已改变，请重新确认后再写入")
        }
        let percent = try FirmwareWriteBattery.checkedPercentage(reading.percentage, protection: selection.protection)
        let reason = selection.protection == .enabled ? "允许写入" : "本次连接已关闭低电量保护"
        appendLog("[电量] 车辆电量 \(percent)%，\(reason)")
        return reading.connection
    }

    func cancelHotspotPreparation() {
        afterTftDismissal = nil
        if preparingTFT { firmwareTask?.cancel() }
        if let pending = pendingHotspotConfirmation {
            answerHotspotConfirmation(pending.id, accepted: false)
        }
    }

    private func answerHotspotConfirmation(_ id: UUID, accepted: Bool) {
        guard let pending = pendingHotspotConfirmation, pending.id == id else { return }
        pendingHotspotConfirmation = nil
        confirm = nil
        pending.answer.resume(returning: accepted)
    }

    /// 每次弹窗使用独立标识，过期按钮和正在取消的任务不能批准下一次传输。
    func confirmAfterJoining(_ title: String, message: String, destructive: Bool,
                             hotspot: TftWiFiInfo, mode: TftWiFiNetwork.JoinMode) async throws {
        try Task.checkCancellation()
        guard confirm == nil, pendingHotspotConfirmation == nil else { throw CancellationError() }
        let network = mode.verification == .userConfirmedSSID
            ? "系统未提供 Wi-Fi 名称。请再次核对设置中已连接「\(hotspot.ssid)」。"
            : "已连接仪表 Wi-Fi「\(hotspot.ssid)」。"
        let id = UUID()
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                pendingHotspotConfirmation = (id, answer)
                confirm = ConfirmState(
                    title: title, message: network + "\n\n" + message,
                    confirmLabel: title, destructive: destructive,
                    onConfirm: { [weak self] in self?.answerHotspotConfirmation(id, accepted: true) },
                    onCancel: { [weak self] in self?.answerHotspotConfirmation(id, accepted: false) }
                )
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.answerHotspotConfirmation(id, accepted: false) }
        }
        guard accepted else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func executeWrite(
        _ kind: WriteKind, selection: WriteSelection, tftTransport: TftWriteTransport?,
        manualHotspot: ManualTftHotspot? = nil, wifiNotice: String? = nil
    ) {
        guard authenticated, writeSelection(for: kind) == selection else {
            alert = AlertState(title: "车辆或固件方案已改变", message: "请重新确认要写入的固件。")
            return
        }
        guard validateWrite(kind, entry: selection.entry), let writeSession = vehicleSession else { return }
        cancelPostFlash(clear: true)
        // 同一个任务涵盖连接、确认、写入、断点重连、校验和重启请求。
        let screen = ScreenAwake()
        busy = true
        preparingTFT = tftTransport == .wifi
        writingFirmware = !preparingTFT
        progress = 0
        progressDetail = ""
        let firmwareTitle = selection.entry?.displayName ?? kind.logTitle
        otaTelemetry = OtaTelemetry(
            firmwareTitle: firmwareTitle,
            transportLabel: tftTransport == .wifi ? "Wi-Fi TCP \(TftWiFiOta.tcpPort)" : "蓝牙 BLE"
        )
        stage = preparingTFT ? "正在连接仪表 Wi-Fi…" : "正在读取车辆电量…"
        if preparingTFT {
            tftWiFiLinkState = .checking("正在连接仪表 Wi-Fi 热点…")
        }
        firmwareTask = Task { [self] in
            #if THEME_STORE
            let live = TransferLive()
            #endif
            defer {
                #if THEME_STORE
                live.finish(success: false, message: "传输已停止")
                #endif
                if tftTransport == .wifi { tftWiFiLinkState = .idle }
                disProgressPlan = nil
                closeStopPrompt()
                firmwareTask = nil
                transferRecord = nil
                refreshInterruptedWrite()
                preparingTFT = false
                writingFirmware = false
                busy = false
                screen.release()
            }
            var wifiPreparing = tftTransport == .wifi
            var recoveryHotspot: TftWiFiInfo?
            var restoreDisplay = false
            let mode = manualHotspot?.mode ?? .automatic

            @MainActor func checkTarget() throws {
                try Task.checkCancellation()
                guard vehicleSession == writeSession, writeSelection(for: kind) == selection else {
                    throw BLEError.message("车辆或固件方案已改变，请重新确认后再写入")
                }
                if let reason = writeRestriction(kind, entry: selection.entry) { throw BLEError.message(reason) }
            }

            var gearBridgeTFT = false
            @MainActor func transmit(hotspot: TftWiFiInfo?) async throws {
                try checkTarget()
                ScreenAwake.reapplyIfNeeded()
                preparingTFT = false
                writingFirmware = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                otaStartedAt = Date()
                otaLastAt = nil
                otaLastPacket = 0
                otaMsPerPacket = 0
                otaLastUiUpdate = 0
                stage = "正在读取车辆电量…"
                let connection = try await checkFirmwareWriteBattery(kind, selection: selection)
                // 仅恢复刷写前确认开启的设置。状态未知时不代替用户开启。
                if canUseMzMixControls {
                    let reply = try? await client.sendDiagnostic(DisplayCap.readRequest(), session: writeSession,
                                                                  timeout: 2, matches: DisplayCap.isReply)
                    restoreDisplay = reply.flatMap { try? DisplayCap.enabled(from: $0) } == true
                    guard vehicleSession == writeSession, writeSelection(for: kind) == selection else {
                        throw BLEError.message("车辆或固件方案已改变，请重新确认后再写入")
                    }
                }
                stage = "准备固件…"
                progressDetail = "准备写入 · 剩余时间计算中"
                let route = tftTransport.map { "（\($0.rawValue)）" } ?? ""
                appendLog("===== 开始写入 \(firmwareTitle)\(route) =====")
                let firmware: Data
                if let item = selection.entry {
                    firmware = try FirmwareCatalog.load(item.asset)
                } else {
                    guard kind == .customDIS || kind == .customTFT else { throw BLEError.message("请重新选择固件") }
                    firmware = try kind.loadData(profile: selection.profile, customDIS: customDIS, customTFT: customTFT)
                }
                let packetSize = TftWiFiOta.packetSize
                let totalPackets = (firmware.count + packetSize - 1) / packetSize
                otaTelemetry = OtaTelemetry(
                    firmwareTitle: firmwareTitle,
                    transportLabel: tftTransport == .wifi ? "Wi-Fi TCP \(TftWiFiOta.tcpPort)" : "蓝牙 BLE",
                    packetSize: packetSize,
                    totalBytes: firmware.count,
                    sentBytes: 0,
                    packetIndex: 0,
                    packetCount: totalPackets,
                    bytesPerSecond: 0,
                    elapsedSeconds: 0,
                    etaText: "计算中",
                    percent: 0
                )
                let importedHash: String?
                switch kind {
                case .customDIS: importedHash = customDIS?.sha256
                case .customTFT: importedHash = customTFT?.sha256
                default: importedHash = nil
                }
                let hash = importedHash ?? sha256Hex(firmware)
                gearBridgeTFT = kind.isTFT && FirmwareCatalog.isGearBridgeTFT(sha256: hash)
                appendLog("[FW] \(firmwareTitle) size=\(firmware.count) sha256=\(hash.prefix(16))…")
                let onTransferStart: @MainActor () -> Void = { [weak self] in
                    guard let self else { return }
                    let record = FirmwareResume(kind: kind, profile: selection.profile, transport: tftTransport, sha256: hash)
                    self.transferRecord = record
                    self.resumeStore?.save(record, for: writeSession.serial)
                    self.canStopTFT = kind.isTFT
                    #if THEME_STORE
                    live.start(kind.isTFT ? "TFT 彩屏升级" : "DIS 仪表升级")
                    #endif
                }
                let onFinalizing: @MainActor () -> Void = { [weak self] in self?.closeStopPrompt() }
                let onStage: (String) -> Void = { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.writingFirmware, self.writeRequestID == selection.requestID else { return }
                        if self.stage != text { self.stage = text }
                        self.appendLog("[OTA] \(text)")
                    }
                }
                let onProgress: (Int, Int, Int) -> Void = { [weak self] percent, index, total in
                    Task { @MainActor in
                        guard let self, self.writingFirmware, self.writeRequestID == selection.requestID else { return }
                        if self.transferRecord?.update(percent: percent) == true, let record = self.transferRecord {
                            self.resumeStore?.save(record, for: writeSession.serial)
                        }
                        let nowTick = ProcessInfo.processInfo.systemUptime
                        let isEdge = index <= 1 || index >= total || percent >= 100
                        if !isEdge && (nowTick - self.otaLastUiUpdate) < 0.08 {
                            return
                        }
                        self.otaLastUiUpdate = nowTick
                        let nextProgress = Double(percent) / 100
                        if self.progress != nextProgress { self.progress = nextProgress }
                        self.updateOTAETA(packetIndex: index, packetCount: total, percent: percent)
                        #if THEME_STORE
                        live.report(percent, index >= total ? "仪表校验中" : "正在写入",
                                    detail: self.otaTelemetry.formattedSpeed + " · " + self.otaTelemetry.etaText)
                        #endif
                    }
                }
                switch tftTransport {
                case .wifi:
                    guard let hotspot else { throw CancellationError() }
                    try await TftWiFiOTAClient().write(
                        firmware: firmware, host: hotspot.host,
                        validateConnection: {
                            try await TftWiFiNetwork.verifyCurrentHotspot(hotspot, allowing: mode.verification)
                            try await self.checkFirmwareWriteBattery(kind, selection: selection, expectedConnection: connection)
                        },
                        onBegin: { wifiPreparing = false },
                        onTransferStart: onTransferStart, onFinalizing: onFinalizing,
                        onStage: onStage, onProgress: onProgress
                    )
                case .bluetooth:
                    try await client.writeTFT(firmware: firmware, expectedConnection: connection,
                                              onTransferStart: onTransferStart, onFinalizing: onFinalizing,
                                              onStage: onStage, onProgress: onProgress)
                case nil:
                    try await client.writeDIS(firmware: firmware, profile: selection.profile, fastRequested: selection.fastDIS,
                                              expectedConnection: connection, onTransferStart: onTransferStart,
                                              onPlan: { [weak self] plan in
                                                  self?.disProgressPlan = plan
                                                  self?.otaTelemetry.packetSize = plan.fast ? 224 : 128
                                                  self?.otaTelemetry.packetCount = plan.packetCount
                                              }, onStage: onStage, onProgress: onProgress)
                }
            }

            do {
                if tftTransport == .wifi {
                    guard let wifiNotice else { throw CancellationError() }
                    let log: (String) -> Void = { [weak self] text in
                        Task { @MainActor in
                            guard let self, self.preparingTFT, self.writeRequestID == selection.requestID else { return }
                            self.appendLog("[TFT Wi-Fi] \(text)")
                        }
                    }
                    try checkTarget()
                    let hotspot: TftWiFiInfo
                    if let manualHotspot {
                        hotspot = manualHotspot.info
                    } else {
                        hotspot = try await upgradeNetwork.read(client, log)
                    }
                    recoveryHotspot = hotspot
                    try checkTarget()
                    // 自动加入的配置在闭包退出时移除。确认和传输必须共用这一次连接。
                    try await upgradeNetwork.withHotspot(hotspot, mode, log) {
                        try checkTarget()
                        ScreenAwake.reapplyIfNeeded()
                        self.tftWiFiLinkState = .checking("已加入热点，等待确认升级")
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        self.stage = "等待确认升级"
                        self.appendLog("[TFT Wi-Fi] 已核对热点，等待确认升级，尚未发送固件")
                        try await self.confirmAfterJoining("确认升级", message: wifiNotice, destructive: true,
                                                           hotspot: hotspot, mode: mode)
                        try checkTarget()
                        try await self.upgradeNetwork.verify(hotspot, mode.verification)
                        try await transmit(hotspot: hotspot)
                    }
                } else {
                    try await transmit(hotspot: nil)
                }
                guard writingFirmware else { throw CancellationError() }
                resumeStore?.remove(for: writeSession.serial)
                mz3SpeedDisplay = nil
                displayCapEnabled = nil
                throttleLoaded = false
                throttleInputs = nil
                lightingLoaded = false
                lightingBaseline = nil
                lighting = LightingProtocol.defaults
                powerSample = nil
                powerPeak = nil
                progress = 1
                stage = "传输及校验完成 · 已请求重启"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                status = "已发送重启请求，等待仪表重启。当前固件版本待核对。"
                appendLog("===== 传输及校验完成，已发送重启请求 =====")
                if gearBridgeTFT {
                    alert = AlertState(title: "已请求 TFT 重启", message: "请等待仪表重新亮屏，再连接并认证。\n\n如需档位键联动，请在「刷机」中选择 MZMIX2024，写入 DIS v14 TFT R5 档位联动版。已安装配套 DIS 可跳过。请在车辆静止时测试升降档键。")
                }
                if displayRestore.schedule(after: writeSession, wasEnabled: restoreDisplay) {
                    appendLog("[F7] 刷写前表显修复已开启，同车重连并认证后将恢复")
                }
                #if THEME_STORE
                live.finish(success: true, message: "传输完成，待核对版本")
                schedulePostFlash(after: writeSession, kind: kind, profile: selection.profile, entry: selection.entry)
                #endif
            } catch where preparingTFT && (Task.isCancelled || error is CancellationError ||
                                           (error as? TftWiFiNetwork.JoinError) == .userDenied) {
                stage = "已取消升级，未发送固件"
                if vehicleSession == writeSession { status = stage }
                appendLog("[TFT Wi-Fi] \(stage)")
            } catch is CancellationError where Task.isCancelled && kind.isTFT {
                stage = "已停止 TFT 写入"
                progressDetail = ""
                status = "请保持车辆供电，重新连接并认证后核对上次固件。"
                appendLog("[OTA] 已按用户要求停止 TFT 写入，未继续校验或请求重启")
            } catch let batteryError as FirmwareWriteBattery.CheckError {
                stage = "已阻止写入"
                progressDetail = ""
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                status = batteryError.localizedDescription
                appendLog("[电量] \(status)")
                alert = AlertState(title: batteryError.title, message: status)
            } catch {
                stage = preparingTFT ? "升级准备失败，未发送固件" : "写入失败"
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                status = error.localizedDescription
                appendLog("===== \(stage)：\(error.localizedDescription) =====")
                if wifiPreparing, !(error is CancellationError), authenticated, writeSelection(for: kind) == selection {
                    offerTftRecovery(kind, selection: selection, hotspot: recoveryHotspot, error: error)
                } else {
                    alert = AlertState(title: preparingTFT ? "未开始升级" : "写入中断", message: error.localizedDescription)
                }
            }
        }
    }

    private func offerTftRecovery(_ kind: WriteKind, selection: WriteSelection, hotspot: TftWiFiInfo?, error: Error) {
        if let hotspot {
            tftHotspotRecovery = TftHotspotRecovery(
                hotspot: hotspot, error: error,
                onContinue: { [weak self] verification in
                    self?.confirmTftRetry(kind, selection: selection, transport: .wifi,
                                          manualHotspot: ManualTftHotspot(info: hotspot, verification: verification))
                },
                onUseBluetooth: { [weak self] in
                    self?.confirmTftRetry(kind, selection: selection, transport: .bluetooth)
                }
            )
        } else {
            alert = AlertState(title: "TFT Wi-Fi 连接失败", message: error.localizedDescription,
                               action: .init(label: "改用蓝牙") { [weak self] in
                guard let self, self.authenticated, self.writeSelection(for: kind) == selection else { return }
                self.requestWrite(kind, transport: .bluetooth, entry: selection.entry)
            })
        }
    }

    private func confirmTftRetry(
        _ kind: WriteKind, selection: WriteSelection, transport: TftWriteTransport, manualHotspot: ManualTftHotspot? = nil
    ) {
        guard tftHotspotRecovery != nil, writeSelection(for: kind) == selection else { return }
        // 保留本次操作直到手动连接页完全关闭，避免保活和弹窗抢占。
        afterTftDismissal = { [weak self] in
            guard let self, self.authenticated, self.writeSelection(for: kind) == selection else {
                self?.alert = AlertState(title: "车辆或固件方案已改变", message: "请重新确认要写入的固件。")
                return
            }
            self.requestWrite(kind, transport: transport, manualHotspot: manualHotspot, entry: selection.entry)
        }
        tftHotspotRecovery = nil
        tftWiFiLinkState = .idle
    }

    func tftHotspotSheetDismissed() {
        let retry = afterTftDismissal
        afterTftDismissal = nil
        retry?()
    }

    func setHandleLight(_ color: Color) {
        guard authenticated, !busy, !extraBusy else { return }
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let white: UInt8 = rgbForceWhiteChannel || (r > 0.99 && g > 0.99 && b > 0.99) ? 255 : 0
        let bytes = Data([UInt8(r * 255), UInt8(g * 255), UInt8(b * 255), white])
        Task {
            do {
                try await client.setHandleRGB(bytes, useResponseWrite: rgbUseResponseWrite)
                appendLog("[RGB] 灯条指令已发送：\(Hex.spaced(bytes))")
                status = "灯条指令已发送（带应答写），请观察两侧灯条"
            } catch {
                status = error.localizedDescription
                alert = AlertState(title: "灯条写入失败", message: error.localizedDescription)
            }
        }
    }

    // MARK: - OTA 剩余时间（对应上游 updateOtaRemainingTime）

    private func updateOTAETA(packetIndex: Int, packetCount: Int, percent: Int) {
        let now = Date()
        if packetCount > 0, packetIndex < packetCount,
           let last = otaLastAt, packetIndex > otaLastPacket {
            let elapsed = now.timeIntervalSince(last) * 1000
            let completed = Double(packetIndex - otaLastPacket)
            if elapsed > 0, completed > 0 {
                let sample = elapsed / completed
                otaMsPerPacket = otaMsPerPacket <= 0 ? sample : otaMsPerPacket * 0.82 + sample * 0.18
            }
        }
        otaLastAt = now
        otaLastPacket = packetIndex

        if packetCount <= 0 || packetIndex >= packetCount {
            let elapsed = max(0.1, now.timeIntervalSince(otaStartedAt))
            otaTelemetry.packetIndex = packetCount
            otaTelemetry.packetCount = packetCount
            otaTelemetry.sentBytes = otaTelemetry.totalBytes
            otaTelemetry.elapsedSeconds = elapsed
            otaTelemetry.bytesPerSecond = Double(otaTelemetry.totalBytes) / elapsed
            otaTelemetry.etaText = percent >= 100 ? "00:00" : "车机校验中"
            otaTelemetry.percent = percent
            progressDetail = percent >= 100
                ? "\(packetIndex)/\(packetCount) 包 · 100% · 预计剩余 00:00"
                : "\(packetIndex)/\(packetCount) 包 · \(percent)% · 车机校验中"
            return
        }
        var msPerPacket = otaMsPerPacket
        if msPerPacket <= 0, packetIndex >= 3 {
            let total = now.timeIntervalSince(otaStartedAt) * 1000
            if total > 0 { msPerPacket = total / Double(packetIndex) }
        }
        let eta: String
        if msPerPacket <= 0 {
            eta = "计算中"
        } else {
            let remaining = max(0, msPerPacket * Double(packetCount - packetIndex))
            eta = Self.formatDuration(milliseconds: remaining)
        }
        let elapsed = max(0.1, now.timeIntervalSince(otaStartedAt))
        let sentBytes = disProgressPlan?.acknowledgedBytes(packetIndex)
            ?? min(otaTelemetry.totalBytes, packetIndex * otaTelemetry.packetSize)
        let speed: Double
        if msPerPacket > 0 {
            speed = Double(sentBytes) / Double(max(1, packetIndex)) / (msPerPacket / 1000.0)
        } else {
            speed = Double(sentBytes) / elapsed
        }
        otaTelemetry.packetIndex = packetIndex
        otaTelemetry.packetCount = packetCount
        otaTelemetry.sentBytes = sentBytes
        otaTelemetry.elapsedSeconds = elapsed
        otaTelemetry.bytesPerSecond = speed
        otaTelemetry.etaText = eta
        otaTelemetry.percent = percent
        progressDetail = "\(packetIndex)/\(packetCount) 包 · \(percent)% · 预计剩余 \(eta)"
    }

    private static func formatDuration(milliseconds: Double) -> String {
        let totalSeconds = max(1, Int((milliseconds + 999) / 1000))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: - 自检

    func runSelfTest(force: Bool = false) {
        // 每次冷启动实测，进程内重复创建视图时才复用成功结果。
        let request = UUID()
        selfTestID = request
        if !force, let cached = Self.passedSelfTest {
            selfTestLines = cached.lines
            selfTestOK = true
            return
        }
        Self.passedSelfTest = nil
        selfTestLines = ["正在运行…"]
        selfTestOK = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ProtocolSelfTest.run()
            }.value
            guard selfTestID == request else { return }
            if result.passed { Self.passedSelfTest = result }
            selfTestLines = result.lines
            selfTestOK = result.passed
            appendLog("[SELFTEST] \(result.passed ? "PASS" : "FAIL") · " + result.lines.joined(separator: " | "))
        }
    }

    // MARK: - 油门爆闪

    func readThrottle() {
        guard canUseMzMixControls, isOperationIdle else { return }
        throttleBusy = true
        Task {
            defer { throttleBusy = false }
            do {
                throttle = try await client.readThrottleFlash()
                throttleLoaded = true
                appendLog("[F2] 读取油门设置：阈值 \(throttle.thresholdPercent)% · 来源 \(throttle.source) · 启用 \(throttle.enabled)")
            } catch {
                throttleLoaded = false
                status = error.localizedDescription
                appendLog("[F2] 读取失败：\(error.localizedDescription)")
            }
        }
    }

    func writeThrottle() {
        guard canUseMzMixControls, isOperationIdle else { return }
        guard throttleLoaded else {
            alert = AlertState(title: "请先读取油门设置", message: "读取当前阈值和校准值后，再写入或恢复默认设置。")
            return
        }
        if throttle.enabled && throttle.thresholdPercent >= 100 {
            alert = AlertState(title: "阈值 100% 不会触发",
                               message: "固件判断的是 raw*100 > 阈值*峰值，阈值 100% 时永远不成立。建议设 30–80%。")
            return
        }
        do { _ = try throttle.validated() } catch {
            alert = AlertState(title: "参数无效", message: error.localizedDescription)
            return
        }
        throttleBusy = true
        Task {
            defer { throttleBusy = false }
            do {
                throttle = try await client.writeThrottleFlash(throttle)
                throttleLoaded = true
                status = "油门爆闪设置已写入"
                appendLog("[F2] 写入成功：\(throttle.enabled ? "启用" : "停用") · 阈值 \(throttle.thresholdPercent)%")
            } catch {
                status = error.localizedDescription
                appendLog("[F2] 写入失败：\(error.localizedDescription)")
                alert = AlertState(title: "写入失败", message: error.localizedDescription)
            }
        }
    }

    func resetThrottle() {
        guard canUseMzMixControls, isOperationIdle else { return }
        guard throttleLoaded else {
            alert = AlertState(title: "请先读取油门设置", message: "读取当前阈值和校准值后，再写入或恢复默认设置。")
            return
        }
        throttleBusy = true
        Task {
            defer { throttleBusy = false }
            do {
                throttle = try await client.resetThrottleFlash()
                throttleLoaded = true
                status = "油门设置已恢复默认"
                appendLog("[F2] 已恢复默认设置")
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func readThrottleInputs() {
        guard canUseMzMixControls, isOperationIdle else { return }
        throttleBusy = true
        Task {
            defer { throttleBusy = false }
            do {
                let inputs = try await client.readThrottleInputs()
                throttleInputs = inputs
                appendLog("[F3] 原始值 A=\(inputs.mcuHandle) B=\(inputs.localHandleAD) C=\(inputs.vcuCanHandleAD) 5V=\(inputs.vcu5vAD) mask=\(inputs.validMask)")
            } catch {
                status = error.localizedDescription
                appendLog("[F3] 读取失败：\(error.localizedDescription)")
            }
        }
    }

    func calibrateThrottle(_ full: Bool) {
        guard let inputs = throttleInputs else { return }
        guard inputs.valid(for: throttle.source) else {
            alert = AlertState(title: "这一路没有数据", message: "当前输入来源（\(throttle.source)）无效，先换一个来源并拧油门确认读数在变。")
            return
        }
        let raw = inputs.value(for: throttle.source)
        if full {
            if raw <= throttle.releasedRaw {
                alert = AlertState(title: "全油门点必须大于松开点",
                                   message: "当前读数 \(raw)，松开点是 \(throttle.releasedRaw)。请把油门拧到底再点「记录全油门」。")
                return
            }
            throttle.fullThrottleRaw = raw
        } else {
            throttle.releasedRaw = raw
        }
        throttle.enabled = false
        appendLog("[F2] 记录\(full ? "全油门" : "松开")点：\(raw)")
    }

    func setThrottleColor(_ color: Color) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        throttle.red = Int((r * 255).rounded())
        throttle.green = Int((g * 255).rounded())
        throttle.blue = Int((b * 255).rounded())
    }

    // MARK: - 灯效 / 功率

    func readLighting() {
        runExtra("读取灯效") {
            self.acceptLighting(try await self.client.readLighting())
        }
    }

    func writeLighting() {
        guard let baseline = lightingBaseline else {
            alert = AlertState(title: "请先读取灯效", message: "读取当前设置后再编辑需要修改的灯区。")
            return
        }
        let edited = lighting
        let zones = Set([LightingProtocol.parking, LightingProtocol.running].filter {
            edited.state($0) != baseline.state($0)
        })
        runExtra(zones.isEmpty ? "刷新灯效" : "写入灯效") {
            self.acceptLighting(try await self.client.writeLighting(edited, editedZones: zones))
        }
    }

    func resetLighting() {
        runExtra("恢复默认灯效") {
            self.acceptLighting(try await self.client.resetLighting())
        }
    }

    private func acceptLighting(_ settings: LightingProtocol.Settings) {
        lighting = settings
        lightingBaseline = settings
        lightingLoaded = true
    }

    func setLightingMode(zone: Int, mode: Int) {
        var state = lighting.state(zone)
        state.mode = mode
        lighting = lighting.with(state)
    }

    func setLightingColor(zone: Int, color: Color) {
        var state = lighting.state(zone)
        state.red = channel(color, 0); state.green = channel(color, 1); state.blue = channel(color, 2)
        lighting = lighting.with(state)
    }

    func setLightingSecondColor(zone: Int, color: Color) {
        var state = lighting.state(zone)
        state.secondRed = channel(color, 0)
        state.secondGreen = channel(color, 1)
        state.secondBlue = channel(color, 2)
        lighting = lighting.with(state)
    }

    func setLightingFrequency(zone: Int, frequency: Int) {
        var state = lighting.state(zone)
        state.strobeHz = frequency
        lighting = lighting.with(state)
    }

    func setPBreatheColor(_ color: Color) {
        pBreathe = (channel(color, 0), channel(color, 1), channel(color, 2))
    }

    func readPBreathe() {
        runExtra("读取 P 档呼吸灯") {
            let c = try await self.client.readPBreathe()
            self.pBreathe = (c.0, c.1, c.2)
        }
    }

    func writePBreathe() {
        runExtra("写入 P 档呼吸灯") {
            let c = try await self.client.writePBreathe(red: self.pBreathe.r, green: self.pBreathe.g, blue: self.pBreathe.b)
            self.pBreathe = (c.0, c.1, c.2)
        }
    }

    func resetPBreathe() {
        runExtra("恢复默认 P 档呼吸灯") {
            let c = try await self.client.resetPBreathe()
            self.pBreathe = (c.0, c.1, c.2)
        }
    }

    func readPowerDiagnostic() {
        runExtra("读取功率") { self.powerSample = try await self.client.readPowerDiagnostic() }
    }

    func readPowerPeak() {
        runExtra("读取功率峰值") { self.powerPeak = try await self.client.readPowerPeak() }
    }

    enum PowerPolling: Equatable {
        case diagnostic
        case peak
    }

    func togglePowerPolling(_ target: PowerPolling) {
        if powerPolling == target {
            stopPowerPolling()
            return
        }
        guard canUseMzMixControls, isOperationIdle else { return }
        powerPolling = target
        powerPollingError = nil
        extraBusy = true
        let deviceID = connectedDeviceID
        let client = self.client
        powerPollingTask = Task { [weak self] in
            defer {
                self?.powerPollingTask = nil
                self?.powerPolling = nil
                self?.extraBusy = false
            }
            var failures = 0
            while !Task.isCancelled, self?.canUseMzMixControls == true, self?.connectedDeviceID == deviceID {
                do {
                    switch target {
                    case .diagnostic:
                        let sample = try await client.readPowerDiagnostic(polling: true)
                        try Task.checkCancellation()
                        self?.powerSample = sample
                    case .peak:
                        let snapshot = try await client.readPowerPeak(polling: true)
                        try Task.checkCancellation()
                        let current = self?.powerPeak?.settings
                        let settings = current?.protocolVersion == snapshot.protocolVersion
                            ? (current ?? snapshot.settings) : snapshot.settings
                        self?.powerPeak = PowerPeak.Snapshot(settings: settings, flags: snapshot.flags,
                                                            raw: snapshot.raw, peak: snapshot.peak,
                                                            percent: snapshot.percent, tick: snapshot.tick)
                    }
                    failures = 0
                    if self?.powerPollingError != nil { self?.powerPollingError = nil }
                } catch {
                    guard !Task.isCancelled, self?.authenticated == true else { return }
                    failures = min(failures + 1, 3)
                    let message = "实时读取失败，正在重试。上次读数可能已过期。"
                    if self?.powerPollingError != message { self?.powerPollingError = message }
                    if failures == 1 { self?.appendLog("[POWER] \(error.localizedDescription)") }
                }
                let delay = failures == 0 ? 500 : failures * 1000
                do { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) } catch { return }
            }
        }
    }

    func stopPowerPolling() {
        guard powerPolling != nil else { return }
        powerPollingTask?.cancel()
        powerPolling = nil
        powerPollingError = nil
    }

    var canUseMzMixControls: Bool {
        connected && authenticated && profile == .mzmix2024 && connectedModelCode == "0WDA"
    }

    func readDisplayCap() {
        updateDisplayCap(nil)
    }

    func toggleDisplayCap() {
        guard let displayCapEnabled else { return }
        updateDisplayCap(!displayCapEnabled)
    }

    private func updateDisplayCap(_ enabled: Bool?) {
        guard canUseMzMixControls else { return }
        let deviceID = connectedDeviceID
        let serial = identity?.serial
        runExtra(enabled == nil ? "读取表显修复状态" : "设置表显修复") {
            do {
                let state: Bool
                if let enabled {
                    state = try await self.client.setDisplayCap(enabled)
                } else {
                    state = try await self.client.readDisplayCap()
                }
                guard self.canUseMzMixControls, self.connectedDeviceID == deviceID,
                      self.identity?.serial == serial else { return }
                self.displayCapEnabled = state
            } catch {
                self.displayCapEnabled = nil
                throw error
            }
        }
    }

    func writePowerPeak() {
        guard let settings = powerPeak?.settings else {
            alert = AlertState(title: "请先读取功率峰值", message: "读取当前设置后再修改阈值和灯效。")
            return
        }
        runExtra("写入功率峰值设置") {
            self.powerPeak = try await self.client.writePowerPeak(settings)
        }
    }

    func clearPowerPeak() {
        runExtra("清除功率峰值") {
            self.powerPeak = try await self.client.clearPowerPeak()
            self.alert = AlertState(title: "峰值已清零", message: "车机会在后续骑行时重新记录功率峰值。")
        }
    }

    var powerPeakSettings: PowerPeak.Settings {
        powerPeak?.settings ?? .default
    }

    private func editPowerPeakSettings(_ update: (inout PowerPeak.Settings) -> Void) {
        guard let snapshot = powerPeak else { return }
        var settings = snapshot.settings
        update(&settings)
        powerPeak = PowerPeak.Snapshot(settings: settings, flags: snapshot.flags,
                                       raw: snapshot.raw, peak: snapshot.peak,
                                       percent: snapshot.percent, tick: snapshot.tick)
    }

    func setPowerPeakEnabled(_ value: Bool) {
        editPowerPeakSettings { $0.enabled = value }
    }

    func setPowerPeakThreshold(_ value: Int) {
        editPowerPeakSettings { $0.thresholdPercent = max(0, min(100, value)) }
    }

    func setPowerPeakColor(_ color: Color) {
        editPowerPeakSettings {
            $0.red = channel(color, 0)
            $0.green = channel(color, 1)
            $0.blue = channel(color, 2)
        }
    }

    func setPowerPeakMode(_ value: Int) {
        editPowerPeakSettings { $0.mode = value }
    }

    func setPowerPeakSecondColor(_ color: Color) {
        editPowerPeakSettings {
            $0.secondRed = channel(color, 0)
            $0.secondGreen = channel(color, 1)
            $0.secondBlue = channel(color, 2)
        }
    }

    func setPowerPeakFrequency(_ value: Int) {
        editPowerPeakSettings { $0.strobeHz = value }
    }

    private func channel(_ color: Color, _ index: Int) -> Int {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let value = [r, g, b][max(0, min(2, index))]
        return Int((value * 255).rounded())
    }

    private func runExtra(_ title: String, _ action: @escaping () async throws -> Void) {
        guard canUseMzMixControls, isOperationIdle else { return }
        extraBusy = true
        Task {
            defer { extraBusy = false }
            do {
                try await action()
                status = "\(title)成功"
                appendLog("[EXTRA] \(title)成功")
            } catch {
                status = "\(title)失败：\(error.localizedDescription)"
                appendLog("[EXTRA] \(title)失败：\(error.localizedDescription)")
            }
        }
    }

    var canUseMz3Display: Bool {
        authenticated && profile == .mz3_30
            && identity.map { Mz3SpeedDisplay.isSupportedSerial($0.serial) } == true
    }

    func readMz3Speed() {
        updateMz3Speed(nil)
    }

    func toggleMz3Speed() {
        guard let state = mz3SpeedDisplay else { return }
        updateMz3Speed(state == .actual ? .limited : .actual)
    }

    private func updateMz3Speed(_ requested: Mz3SpeedDisplay?) {
        guard canUseMz3Display, !busy, !extraBusy else { return }
        let device = connectedDeviceID
        let serial = identity?.serial
        busy = true
        extraBusy = true
        Task {
            defer { busy = false; extraBusy = false }
            do {
                let state = try await client.updateMz3SpeedDisplay(requested)
                guard canUseMz3Display, connectedDeviceID == device, identity?.serial == serial else { return }
                mz3SpeedDisplay = state
                status = state == .actual ? "显示实际速度" : "使用原厂表显"
                appendLog("[MZ3] \(status)")
            } catch {
                mz3SpeedDisplay = nil
                status = error.localizedDescription
                alert = AlertState(title: "速度显示操作失败", message: error.localizedDescription)
            }
        }
    }

    // MARK: - 日志

    private static let logLineLimit = SessionLogStore.limit
    private static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    private var pendingLogs: [String] = []
    private var logFlushTask: Task<Void, Never>?

    func appendLog(_ text: String) {
        pendingLogs.append("[\(Self.logTimeFormatter.string(from: Date()))] \(DiagnosticLogPrivacy.redact(text))")
        flushLogs()
    }

    private func appendBLELog(_ text: String) {
        guard text.hasPrefix("RX ") || text.hasPrefix("TX ") else {
            appendLog(text)
            return
        }
        // Raw frames can arrive in bursts. Batch those publications while keeping
        // connection, authentication and operation results visible immediately.
        pendingLogs.append("[\(Self.logTimeFormatter.string(from: Date()))] \(DiagnosticLogPrivacy.redact(text))")
        if pendingLogs.count >= Self.logLineLimit {
            flushLogs()
            return
        }
        guard logFlushTask == nil else { return }
        logFlushTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.logFlushTask = nil
            self.flushLogs()
        }
    }

    private func flushLogs() {
        logFlushTask?.cancel()
        logFlushTask = nil
        guard !pendingLogs.isEmpty else { return }
        let retained = (logLines + pendingLogs).suffix(Self.logLineLimit)
        pendingLogs.removeAll(keepingCapacity: true)
        logLines = Array(retained)
        logStore?.save(logLines)
    }

    func saveLogsBeforeSuspension() {
        flushLogs()
        logStore?.flush()
    }

    func logTextForCopy(previous: Bool = false) -> String {
        if previous { return previousLogLines.joined(separator: "\n") }
        flushLogs()
        return logLines.joined(separator: "\n")
    }

    func clearLog() {
        logFlushTask?.cancel()
        logFlushTask = nil
        pendingLogs.removeAll(keepingCapacity: true)
        logStore?.clear()
        if !logLines.isEmpty { logLines.removeAll() }
    }

    func clearPreviousLog() {
        previousLogLines.removeAll()
    }
}

// MARK: - 写入类型

enum WriteKind: String, Codable, CaseIterable {
    case disStock
    case disSpeed
    case nzmixPurpleStrobe
    case disVoltageStock
    case disVoltageUnlock
    case disRescue
    case lightingFirmware
    case lightingFirmwareV12
    case lightingFirmwareV13
    case lightingFirmwareV14
    case mzMixPowerPanel
    case mzMixPowerPanelV17
    case lightingMagicV5
    case mzMixTftRglyphV5
    case mzMixTftPowerMenu18
    case mzMixTftAsuka
    case mzMixTftSilver
    case mzMixTftHalfMenu
    case tftEva01
    case tftEva02
    case tftChiren
    case mz3SpeedToggleFirmware
    case mz3TftEgg
    case mmax2TftReference
    case mmax2TftCardToggle
    case mmax2TftCardToggle262
    #if THEME_STORE && !NTM_LOCAL
    case mmax2TftMarket8_257
    case mmax2TftMarket8_262
    #endif
    case tftStock
    case customDIS
    case customTFT

    var isTFT: Bool {
        switch self {
        #if THEME_STORE && !NTM_LOCAL
        case .mmax2TftMarket8_257, .mmax2TftMarket8_262: return true
        #endif
        case .tftStock, .mz3TftEgg, .mzMixPowerPanel, .tftEva01, .tftEva02, .tftChiren,
             .mzMixPowerPanelV17, .mzMixTftRglyphV5, .mzMixTftPowerMenu18, .mzMixTftAsuka,
             .mzMixTftSilver, .mzMixTftHalfMenu,
             .mmax2TftReference, .mmax2TftCardToggle, .mmax2TftCardToggle262, .customTFT: return true
        default: return false
        }
    }

    var logTitle: String {
        switch self {
        case .disStock: return "DIS 原厂"
        case .disSpeed: return "DIS 显示解锁"
        case .nzmixPurpleStrobe: return FirmwareCatalog.nzmixPurpleStrobe.label
        case .disVoltageStock: return "DIS 原厂 + 时间电压"
        case .disVoltageUnlock: return "DIS 显示解锁 + 时间电压"
        case .disRescue: return "DIS F2Z 救砖"
        case .lightingFirmware: return "灯效固件 v7"
        case .lightingFirmwareV12: return "灯效固件 v12"
        case .lightingFirmwareV13: return "灯效固件 v13"
        case .lightingFirmwareV14: return "DIS 菜单配套固件 v14 TFT R5"
        case .mzMixPowerPanel: return "TFT 实用版 v20.2"
        case .mzMixPowerPanelV17: return "TFT 功率面板 v17"
        case .lightingMagicV5: return "魔改 v5 · 解锁 25"
        case .mzMixTftRglyphV5: return FirmwareCatalog.mzMixTftRglyphV5.label
        case .mzMixTftPowerMenu18: return FirmwareCatalog.mzMixTftPowerMenu18.label
        case .mzMixTftAsuka: return FirmwareCatalog.mzMixTftAsuka.label
        case .mzMixTftSilver: return FirmwareCatalog.mzMixTftSilver.label
        case .mzMixTftHalfMenu: return FirmwareCatalog.mzMixTftHalfMenu.label
        case .tftEva01: return FirmwareCatalog.mzMixTftEva01.label
        case .tftEva02: return FirmwareCatalog.mzMixTftEva02.label
        case .tftChiren: return FirmwareCatalog.mzMixTftChiren.label
        case .mz3SpeedToggleFirmware: return "MZ3 可控速度显示 DIS"
        case .mz3TftEgg: return "MZ3 TFT 彩蛋版"
        case .mmax2TftReference: return FirmwareCatalog.mmax2TftReference.label
        case .mmax2TftCardToggle: return FirmwareCatalog.mmax2TftCardToggle.label
        case .mmax2TftCardToggle262: return FirmwareCatalog.mmax2TftCardToggle262.label
        #if THEME_STORE && !NTM_LOCAL
        case .mmax2TftMarket8_257: return FirmwareCatalog.mmax2TftMarket8_257.label
        case .mmax2TftMarket8_262: return FirmwareCatalog.mmax2TftMarket8_262.label
        #endif
        case .tftStock: return "TFT 原厂"
        case .customDIS: return "自定义 DIS 固件"
        case .customTFT: return "自定义 TFT 固件"
        }
    }

    struct Description {
        let title: String
        let message: String
    }

    func describe(profile: FirmwareProfile, customDIS: CustomFirmware?, customTFT: CustomFirmware?) -> Description {
        switch self {
        case .disStock:
            guard let asset = FirmwareCatalog.stock(for: profile) else {
                return Description(title: "DIS 原厂", message: "当前方案没有原厂恢复固件。")
            }
            let compatibility = profile.manualFirmwareWriteNote.map { "\n\n\($0)" } ?? ""
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\(asset.size) 字节\n\n将写入 DIS 板（0x01）。\(compatibility)")
        case .disSpeed:
            guard let asset = FirmwareCatalog.speed(for: profile) else {
                return Description(title: "DIS 显示固件", message: "当前方案没有内置显示固件。")
            }
            let effect = profile.manualFirmwareWriteNote ?? (profile == .fz3_110
                ? "仅解除仪表速度显示封顶。iOS 实车刷写待验证。"
                : "只改写显示/限速相关数据，需自行承担合规与安全风险。")
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\(asset.thirdParty ? "⚠️ 第三方用户上传固件，请自行确认来源。\n" : "")"
                    + effect
            )
        case .nzmixPurpleStrobe:
            let asset = FirmwareCatalog.nzmixPurpleStrobe
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\(asset.size) 字节\n\n第三方用户上传，仅适用于 NZMIX 的 DIS 板。此包可能改变限速相关设置，实车兼容性待验证。")
        case .disVoltageStock, .disVoltageUnlock:
            let stock = (self == .disVoltageStock)
            let asset = FirmwareCatalog.voltage(for: profile, stock: stock)
            return Description(title: asset?.label ?? "时间电压固件",
                               message: "\(asset?.fileName ?? "")\n\nV1 使用原电压源 0xB1；V2 使用与保护板一致的 0x33。")
        case .mz3SpeedToggleFirmware:
            let asset = FirmwareCatalog.mz3SpeedToggle
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n将写入 MZ3 30 的 DIS 板（0x01）。")
        case .mz3TftEgg:
            let asset = FirmwareCatalog.mz3TftEgg
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n将写入 MZ3 30 的 TFT 板（0x23）。仪表菜单开关需配套 DIS。")
        #if THEME_STORE && !NTM_LOCAL
        case .mmax2TftMarket8_257, .mmax2TftMarket8_262:
            guard let asset = bundledAsset(for: profile) else {
                return Description(title: logTitle, message: "请先选择 MMAX2 110P 固件方案。")
            }
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\(asset.size) 字节\n\n将写入 TFT 板（0x23）。"
                                    + FirmwareCatalog.market8Note(for: asset))
        #endif
        case .mmax2TftCardToggle262:
            let asset = FirmwareCatalog.mmax2TftCardToggle262
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\(asset.size) 字节\n\n将写入 TFT 板（0x23）。"
                                + FirmwareCatalog.mmax2TftCardToggle262Note)
        case .mmax2TftReference, .mmax2TftCardToggle:
            let asset = self == .mmax2TftReference ? FirmwareCatalog.mmax2TftReference : FirmwareCatalog.mmax2TftCardToggle
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\n\(asset.size) 字节\n\n"
                    + "来源为 M3 95C TFT v2.5.17，已在 QEMU 验证。MMAX2 110P 实车兼容性待验证。将写入 TFT 板（0x23）。"
            )
        case .lightingFirmware:
            let asset = FirmwareCatalog.lightingFirmware
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n仅适用于 MZMIX2024 的 DIS v601。写入后 DIS 才支持 F2/F3 的灯光设置命令。"
            )
        case .lightingFirmwareV12:
            let asset = FirmwareCatalog.lightingFirmwareV12
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\n仅适用于 MZMIX2024（0WDA）的 DIS v601，包含上游 v12 灯效和表显修复。iOS 实车刷写待验证。")
        case .lightingFirmwareV13:
            let asset = FirmwareCatalog.lightingFirmwareV13
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\n仅适用于 MZMIX2024（0WDA）的 DIS v601。修复单色功率触发时行车灯标记的颜色。iOS 实车刷写待验证。")
        case .lightingFirmwareV14:
            let asset = FirmwareCatalog.lightingFirmwareV14
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\n仅适用于 MZMIX2024（0WDA）的 DIS v601。DIS v14 TFT R5 需配套 TFT v341 实用版 v20.2，才能用档位键切换 TFT 菜单选项。iOS 实车刷写待验证。")
        case .mzMixPowerPanelV17, .mzMixTftRglyphV5, .mzMixTftPowerMenu18, .mzMixTftAsuka,
             .mzMixTftSilver, .mzMixTftHalfMenu, .lightingMagicV5:
            guard let asset = bundledAsset(for: profile) else {
                return Description(title: logTitle, message: "请先选择 MZMIX2024 方案。")
            }
            let note: String
            switch self {
            case .mzMixPowerPanelV17:
                note = "自有 TFT v17 功率面板：左侧状态卡显示电压、电流、功率与速度条。需配套魔改 v5，实车兼容性待验证。"
            case .lightingMagicV5:
                note = "自有魔改 v5：在灯效 v14 底座上做 25km/h 解锁持久化（写 flash，掉电不回升），灯效参数仍由 App 运行时下发。需配套 TFT v17。"
            default:
                note = FirmwareCatalog.mzMixThemeWarning
            }
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\(asset.size) 字节\n\n\(note)")
        case .tftEva01, .tftEva02, .tftChiren:
            guard let asset = bundledAsset(for: profile) else {
                return Description(title: logTitle, message: "请先选择 MZMIX2024 方案。")
            }
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\(asset.size) 字节\n\n\(FirmwareCatalog.mzMixThemeWarning)")
        case .mzMixPowerPanel:
            let asset = FirmwareCatalog.mzMixPowerPanel
            return Description(title: asset.label,
                               message: "\(asset.fileName)\n\n请确认车辆为 MZMIX2024（0WDA），TFT 型号为 Z019CYX25E8C8297，原厂固件为 v341。TFT 实用版 v20.2 需配套 DIS v14 TFT R5，才能用档位键切换 TFT 菜单选项。实车兼容性待验证。")
        case .disRescue:
            let asset = FirmwareCatalog.rescue(for: profile) ?? FirmwareCatalog.f2zRescue
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n仅用于 F2Z 被 MZ2024 DIS 引导层拒绝 raw F2ZVCU 的情况。\n外层是 RAW MZMIXVC1，内部 F2Z v865 载荷不变。"
            )
        case .tftStock:
            guard let asset = FirmwareCatalog.tft(for: profile) else {
                return Description(title: "TFT 原厂", message: "当前型号没有可下载的 TFT 固件。")
            }
            let validation: String
            switch profile {
            case .mmax2:
                validation = "\n\n" + FirmwareCatalog.mmax2TftStockNote
            case .fz3_110, .fz330:
                validation = "\n\n文件与 MZ3 30 原厂 v607 的 SHA-256 一致，\(profile.rawValue) 尚未实车刷写验证。"
            case .mzmax2025:
                validation = "\n\n原厂 TFT 与 MZ3 30 v607 共用载荷。\(profile.manualFirmwareWriteNote ?? "")"
            default:
                validation = ""
            }
            return Description(title: FirmwareCatalog.tftLabel(for: profile) ?? asset.label,
                               message: "\(asset.fileName)\nsize \(asset.size)\n\n将写入 TFT 板（0x23），耗时较长，请保持仪表供电。\(validation)")
        case .customDIS, .customTFT:
            let target = isTFT ? "TFT" : "DIS"
            guard let file = isTFT ? customTFT : customDIS else {
                return Description(title: "自定义 \(target)", message: "尚未选择固件。")
            }
            let recognition = file.knownLabel.map { "\n已识别：\($0)" } ?? ""
            var source = file.isMMAX2Reference ? "\n参考包基于 M3 95C，MMAX2 110P 实车兼容性待验证。" : ""
            if let asset = file.market8Asset {
                source = "\n" + FirmwareCatalog.market8Note(for: asset)
            } else if file.isMMAX2TftStock {
                source += "\n" + FirmwareCatalog.mmax2TftStockNote
            } else if file.isMMAX2TftCardToggle262 {
                source += "\n" + FirmwareCatalog.mmax2TftCardToggle262Note
            }
            if file.isMzMixTheme {
                source += "\n\(FirmwareCatalog.mzMixThemeWarning)"
            }
            if let config = file.f2zLighting {
                source += "\n\(config.summary) · \(config.displayNote)\n\(F2ZLightingGenerator.warning)"
            }
            return Description(title: "自定义 \(target)：\(file.name)",
                               message: "\(file.size) 字节\nSHA-256 \(file.sha256.prefix(16))…\(recognition)\n\(file.containerStatus)\(source)")
        }
    }

    /// 按钮与实际读取使用同一份资源映射，避免校验和写入指向不同的包。
    func bundledAsset(for profile: FirmwareProfile) -> FirmwareAsset? {
        switch self {
        case .disStock: return FirmwareCatalog.stock(for: profile)
        case .disSpeed: return FirmwareCatalog.speed(for: profile)
        case .disVoltageStock, .disVoltageUnlock:
            return FirmwareCatalog.voltage(for: profile, stock: self == .disVoltageStock)
        case .disRescue: return FirmwareCatalog.rescue(for: profile)
        case .tftStock: return FirmwareCatalog.tft(for: profile)
        case .nzmixPurpleStrobe: return profile == .nzmix ? FirmwareCatalog.nzmixPurpleStrobe : nil
        case .mz3SpeedToggleFirmware: return profile == .mz3_30 ? FirmwareCatalog.mz3SpeedToggle : nil
        case .mz3TftEgg: return profile == .mz3_30 ? FirmwareCatalog.mz3TftEgg : nil
        #if THEME_STORE && !NTM_LOCAL
        case .mmax2TftMarket8_257: return profile == .mmax2 ? FirmwareCatalog.mmax2TftMarket8_257 : nil
        case .mmax2TftMarket8_262: return profile == .mmax2 ? FirmwareCatalog.mmax2TftMarket8_262 : nil
        #endif
        case .mmax2TftCardToggle262: return profile == .mmax2 ? FirmwareCatalog.mmax2TftCardToggle262 : nil
        case .mmax2TftReference: return profile == .mmax2 ? FirmwareCatalog.mmax2TftReference : nil
        case .mmax2TftCardToggle: return profile == .mmax2 ? FirmwareCatalog.mmax2TftCardToggle : nil
        case .lightingFirmware: return profile == .mzmix2024 ? FirmwareCatalog.lightingFirmware : nil
        case .lightingFirmwareV12: return profile == .mzmix2024 ? FirmwareCatalog.lightingFirmwareV12 : nil
        case .lightingFirmwareV13: return profile == .mzmix2024 ? FirmwareCatalog.lightingFirmwareV13 : nil
        case .lightingFirmwareV14: return profile == .mzmix2024 ? FirmwareCatalog.lightingFirmwareV14 : nil
        case .tftEva01: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftEva01 : nil
        case .tftEva02: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftEva02 : nil
        case .tftChiren: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftChiren : nil
        case .mzMixPowerPanel: return profile == .mzmix2024 ? FirmwareCatalog.mzMixPowerPanel : nil
        case .mzMixPowerPanelV17: return profile == .mzmix2024 ? FirmwareCatalog.mzMixPowerPanelV17 : nil
        case .lightingMagicV5: return profile == .mzmix2024 ? FirmwareCatalog.lightingMagicV5 : nil
        case .mzMixTftRglyphV5: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftRglyphV5 : nil
        case .mzMixTftPowerMenu18: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftPowerMenu18 : nil
        case .mzMixTftAsuka: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftAsuka : nil
        case .mzMixTftSilver: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftSilver : nil
        case .mzMixTftHalfMenu: return profile == .mzmix2024 ? FirmwareCatalog.mzMixTftHalfMenu : nil
        case .customDIS, .customTFT: return nil
        }
    }

    func loadData(profile: FirmwareProfile, customDIS: CustomFirmware?, customTFT: CustomFirmware?) throws -> Data {
        switch self {
        case .customDIS:
            guard let customDIS else { throw BLEError.message("尚未选择自定义 DIS 文件") }
            return customDIS.data
        case .customTFT:
            guard let customTFT else { throw BLEError.message("尚未选择自定义 TFT 文件") }
            return customTFT.data
        default:
            guard let asset = bundledAsset(for: profile) else {
                throw BLEError.message("当前方案没有该项固件")
            }
            return try FirmwareCatalog.load(asset)
        }
    }
}

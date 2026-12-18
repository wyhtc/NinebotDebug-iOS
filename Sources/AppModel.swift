import Foundation
import SwiftUI
import UIKit
import CoreBluetooth

struct CustomFirmware {
    let name: String
    let data: Data
    var size: Int { data.count }
    var sha256: String { sha256Hex(data) }
}

struct ConfirmState: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmLabel: String
    let destructive: Bool
    let onConfirm: () -> Void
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

struct AlertState: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor
final class AppModel: ObservableObject {
    // 连接状态
    @Published var status = "等待扫描"
    @Published var deviceTitle = "未连接"
    @Published var connected = false
    @Published var authenticated = false

    // 扫描
    @Published var hits: [ScanHit] = []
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
    /// nil = 尚未检测；true = F1 灯效协议可用（已刷 v14）；false = 未刷/被覆盖
    @Published var lightingFirmwareReady: Bool?
    @Published var powerSample: PowerDiagnostic.Sample?
    @Published var powerPeak: PowerPeak.Snapshot?
    @Published var extraBusy = false
    @Published var mz3Toggle: VehicleBLEClient.Mz3SpeedToggle?
    // 电池容量（BFG 计量模块 0x10 / 寄存器 0x00）
    @Published var batteryVoltage = 72
    @Published var batteryCapacityAh = 20.0
    @Published var batteryProfile: Int?
    @Published var batteryBusy = false
    @Published var batteryOriginal: Int?
    // 调试台
    @Published var debugHex = "5AA5013E10010002"
    @Published var debugReply = ""
    @Published var debugBusy = false
    @Published var debugModule = 0x10
    @Published var debugIndex = "00"
    @Published var lastDeviceID: UUID?
    @Published var lastDeviceName = ""
    @Published var profile: FirmwareProfile = .mzmix2024

    // 固件
    @Published var customDIS: CustomFirmware?
    @Published var customTFT: CustomFirmware?
    @Published var checks: [String: String] = [:]

    // 操作
    @Published var busy = false
    /// 仅固件写入（OTA）时为 true；配对/认证等操作不算
    @Published var otaActive = false
    @Published var stage = ""
    @Published var progress: Double = 0
    @Published var progressDetail = ""
    @Published var logLines: [String] = []
    @Published var confirm: ConfirmState?
    @Published var alert: AlertState?
    @Published var lastRGB = Color(red: 1.0, green: 0.25, blue: 0.63)
    @Published var rgbForceWhiteChannel = true
    @Published var rgbUseResponseWrite = true
    @Published var appearance: AppearanceMode = .light
    @Published var selfTestLines: [String] = []
    var otaStartedAt = Date()
    var otaLastAt: Date?
    var otaLastPacket = 0
    var otaMsPerPacket: Double = 0
    @Published var selfTestOK: Bool?

    let client = VehicleBLEClient()
    let keyStore = PairingKeyStore()
    var connectedDeviceID: UUID?

    let disclaimerKey = "ninebot.disclaimer.accepted.v1"

    init() {
        showDisclaimer = !UserDefaults.standard.bool(forKey: disclaimerKey)
        client.onStatus = { [weak self] text in
            DispatchQueue.main.async {
                guard let self, self.status != text else { return }
                self.status = text
            }
        }
        client.onLog = { [weak self] text in self?.appendLog(text) }
        client.onIdentity = { [weak self] identity in self?.handleIdentity(identity) }
        client.onAuthenticated = { [weak self] in
            self?.authenticated = true
            self?.appendLog("[AUTH] Encryption2 认证成功")
            self?.startKeepAlive()
            self?.probeLightingFirmware()
        }
        client.onDisconnected = { [weak self] reason in
            self?.stopKeepAlive()
            self?.connected = false
            self?.authenticated = false
            self?.identity = nil
            self?.status = reason
            self?.appendLog("[BLE] \(reason)")
        }
        client.onScanUpdate = { [weak self] hits in
            self?.hits = hits
        }
        client.onScanFinished = { [weak self] in
            guard let self else { return }
            self.scanning = false
            if !self.hits.isEmpty { self.showScanSheet = true }
        }
        client.onBluetoothState = { [weak self] state in
            if state == .poweredOn, !(self?.scanning ?? false) {
                self?.status = "蓝牙已就绪，可以扫描车辆"
            }
        }
        if let saved = UserDefaults.standard.string(forKey: "ninebot.appearance"),
           let mode = AppearanceMode(rawValue: saved) {
            appearance = mode
        }
        if let saved = UserDefaults.standard.string(forKey: "ninebot.profile"),
           let value = FirmwareProfile(rawValue: saved) {
            profile = value
        }
        if let saved = UserDefaults.standard.string(forKey: "ninebot.lastDeviceID"),
           let uuid = UUID(uuidString: saved) {
            lastDeviceID = uuid
            lastDeviceName = UserDefaults.standard.string(forKey: "ninebot.lastDeviceName") ?? ""
        }
        refreshSavedKeys()
        Task { self.runSelfTest() }
    }


    var pendingLogs: [String] = []
    var logFlushScheduled = false
    @Published var pendingDisplayCapRestore = false
    var keepAliveTask: Task<Void, Never>?
    @Published var displayCapEnabled: Bool?
}

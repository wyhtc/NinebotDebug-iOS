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
    @Published var deviceMeta = "点击「扫描车辆」查找附近的九号仪表"
    @Published var connected = false
    @Published var authenticated = false
    @Published var bluetoothState: CBManagerState = .unknown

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
            self?.deviceMeta = "连接已断开"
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
    @Published var pBreathe = (r: PBreathe.defaultRed, g: PBreathe.defaultGreen, b: PBreathe.defaultBlue)
    private static let updateRepo = "wyhtc/NinebotDebug-iOS"
}

// MARK: - 测试分支独有：更新检查 + P 档呼吸灯

@MainActor
extension AppModel {
    func checkForUpdate(manual: Bool = false) {
        let localVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let localBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0
        guard let url = URL(string: "https://api.github.com/repos/\(Self.updateRepo)/releases?per_page=20") else { return }
        Task {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 12
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                    if manual { alert = AlertState(title: "检查更新失败", message: "返回格式不对") }
                    return
                }
                guard let rel = list.first(where: { item in
                          (item["prerelease"] as? Bool) == true
                              && ((item["tag_name"] as? String) ?? "").hasPrefix("test-v")
                      }),
                      let tag = rel["tag_name"] as? String,
                      let asset = (rel["assets"] as? [[String: Any]])?.first(where: {
                          (($0["name"] as? String) ?? "").hasSuffix(".ipa")
                      }),
                      let download = asset["browser_download_url"] as? String else {
                    if manual {
                        alert = AlertState(title: "没有发现测试包", message: "自己的仓库里还没有 test 预发布包。")
                    }
                    return
                }
                let remoteVersion = Self.versionFromTestTag(tag)
                let remoteBuild = Self.buildFromTestTag(tag)
                let newer = Self.versionNewer(remoteVersion, than: localVersion)
                    || (remoteVersion == localVersion && remoteBuild > localBuild)
                if newer {
                    // 同一个包只主动提示一次；tag 里带 build 号，出新包会再提示
                    let prompted = UserDefaults.standard.string(forKey: "ninebot.lastPromptedUpdate") ?? ""
                    if manual || prompted != tag {
                        UserDefaults.standard.set(tag, forKey: "ninebot.lastPromptedUpdate")
                        presentUpdate(tag: tag, remoteVersion: remoteVersion, remoteBuild: remoteBuild,
                                      localVersion: localVersion, localBuild: localBuild, download: download)
                    }
                } else if manual {
                    alert = AlertState(title: "已是最新测试版",
                                       message: "当前 \(localVersion) b\(localBuild)，没有更新的测试包。")
                }
            } catch {
                if manual { alert = AlertState(title: "检查更新失败", message: error.localizedDescription) }
            }
        }
    }

    private func presentUpdate(tag: String, remoteVersion: String, remoteBuild: Int,
                               localVersion: String, localBuild: Int, download: String) {
        confirm = ConfirmState(
            title: "发现新测试版 \(remoteVersion) b\(remoteBuild)",
            message: "当前 \(localVersion) b\(localBuild)，内含魔改灯效固件。\n\n下载地址：\n\(download)",
            confirmLabel: "去下载",
            destructive: false,
            onConfirm: {
                if let u = URL(string: download) { UIApplication.shared.open(u) }
            }
        )
        appendLog("[UPDATE] 发现新测试版 \(tag)（当前 \(localVersion) b\(localBuild)）")
    }

    func readPBreathe() {
        runExtra("读取 P 档呼吸灯") {
            let c = try await self.client.readPBreathe()
            self.pBreathe = (c.0, c.1, c.2)
        }
    }

    func resetPBreathe() {
        runExtra("恢复默认 P 档呼吸灯") {
            let c = try await self.client.resetPBreathe()
            self.pBreathe = (c.0, c.1, c.2)
        }
    }

    func setPBreatheColor(_ color: Color) {
        pBreathe = (channel(color, 0), channel(color, 1), channel(color, 2))
    }

    func writePBreathe() {
        runExtra("写入 P 档呼吸灯") {
            let c = try await self.client.writePBreathe(red: self.pBreathe.r, green: self.pBreathe.g, blue: self.pBreathe.b)
            self.pBreathe = (c.0, c.1, c.2)
        }
    }

    private static func versionFromTestTag(_ tag: String) -> String {
        var s = tag
        if s.hasPrefix("test-") { s.removeFirst(5) }
        if s.hasPrefix("v") { s.removeFirst(1) }
        if let r = s.range(of: "-b") { s = String(s[..<r.lowerBound]) }
        return s
    }

    private static func buildFromTestTag(_ tag: String) -> Int {
        guard let r = tag.range(of: "-b") else { return 0 }
        return Int(tag[r.upperBound...]) ?? 0
    }

    private static func versionNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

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
    @Published var pBreathe = (r: 255, g: 105, b: 180)
    @Published var powerSample: PowerDiagnostic.Sample?
    @Published var powerPeak: PowerPeak.Snapshot?
    @Published var extraBusy = false
    @Published var mz3Toggle: VehicleBLEClient.Mz3SpeedToggle?
    // 紧急制动双闪
    @Published var emergencyEnabled = false
    @Published var emergencyThreshold = 150      // 负功率阈值（raw <= -threshold 触发）
    @Published var emergencyState = "未启用"
    @Published var emergencyLastTrigger: Date?
    @Published var emergencyMinRaw: Int?
    @Published var emergencySamples = 0
    private var emergencyTask: Task<Void, Never>?
    private var emergencyFlashing = false
    private var emergencyCooldownUntil: Date?
    private var lightingBackup: LightingProtocol.Settings?
    @Published var lastDeviceID: UUID?
    @Published var lastDeviceName = ""
    @Published var profile: FirmwareProfile = .untested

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
    private var otaStartedAt = Date()
    private var otaLastAt: Date?
    private var otaLastPacket = 0
    private var otaMsPerPacket: Double = 0
    @Published var selfTestOK: Bool?

    let client = VehicleBLEClient()
    private let keyStore = PairingKeyStore()
    private var connectedDeviceID: UUID?

    private let disclaimerKey = "ninebot.disclaimer.accepted.v1"

    init() {
        showDisclaimer = !UserDefaults.standard.bool(forKey: disclaimerKey)
        client.onStatus = { [weak self] text in self?.status = text }
        client.onLog = { [weak self] text in self?.appendLog(text) }
        client.onIdentity = { [weak self] identity in self?.handleIdentity(identity) }
        client.onAuthenticated = { [weak self] in
            self?.authenticated = true
            self?.appendLog("[AUTH] Encryption2 认证成功")
        }
        client.onDisconnected = { [weak self] reason in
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

    // MARK: - 扫描与连接

    func acceptDisclaimer() {
        UserDefaults.standard.set(true, forKey: disclaimerKey)
        showDisclaimer = false
    }

    func startScan(unfiltered: Bool = false) {
        guard !scanning else { return }
        scanning = true
        hits = []
        status = unfiltered ? "无过滤扫描中…" : "扫描中，请让车辆仪表保持通电…"
        client.startScan(unfiltered: unfiltered)
    }

    func showScanner() {
        showScanSheet = true
    }

    func reconnectLast() {
        guard let id = lastDeviceID, !lastDeviceName.isEmpty else {
            alert = AlertState(title: "没有可重连的设备", message: "先扫描连接一次，之后就可以绕过扫描直连。")
            return
        }
        showScanSheet = false
        connectedDeviceID = id
        deviceTitle = VehicleModelCatalog.displayName(lastDeviceName) ?? lastDeviceName
        deviceMeta = "\(lastDeviceName) · 正在直连"
        status = "正在直连上次的设备…"
        appendLog("[BLE] 直连 \(lastDeviceName) (\(id.uuidString.prefix(8)))")
        client.connectKnown(id: id, name: lastDeviceName)
    }

    func connect(_ hit: ScanHit) {
        showScanSheet = false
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
        lastDeviceName = hit.name
        UserDefaults.standard.set(hit.id.uuidString, forKey: "ninebot.lastDeviceID")
        UserDefaults.standard.set(hit.name, forKey: "ninebot.lastDeviceName")
        deviceTitle = VehicleModelCatalog.displayName(target.name) ?? (target.name.isEmpty ? "Ninebot 车辆" : target.name)
        deviceMeta = "\(target.name) · 正在连接"
        status = "正在连接…"
        appendLog("[BLE] 连接 \(target.name) (\(target.shortIdentifier))")
        client.connect(target)
    }

    /// 离开仪表调试页时调用：停掉扫描，避免后台继续占着 BLE
    func stopScanIfNeeded() {
        if scanning {
            client.stopScan()
            scanning = false
        }
        showScanSheet = false
    }

    func disconnect() {
        client.disconnect()
        connected = false
        authenticated = false
        identity = nil
        hasSavedKey = false
        deviceTitle = "未连接"
        deviceMeta = "点击「扫描车辆」查找附近的九号仪表"
        status = "已断开"
    }

    private func handleIdentity(_ identity: VehicleIdentity) {
        self.identity = identity
        connected = true
        hasSavedKey = connectedDeviceID.flatMap { keyStore.load(for: $0) } != nil
        deviceMeta = "\(identity.serial) · \(identity.savedKey ? "车辆已保存密钥" : "车辆未保存密钥")"
        if let model = VehicleModelCatalog.displayName(identity.serial) {
            deviceTitle = model
        }
        autoSelectProfile(for: identity.serial)
        appendLog("[ID] SN=\(identity.serial) savedKey=\(identity.savedKey) auth=\(Hex.string(Data(identity.authParameter)))")
        status = identity.savedKey ? "已读取车辆身份，可使用已保存密钥登录" : "已读取车辆身份，需要临时配对"
        // 不自动登录：车端可能已换密钥，自动发 0x5D 会占住请求槽，
        // 还会把连接拖到车端主动断开，导致来不及配对。
    }

    private func autoSelectProfile(for serial: String) {
        let code = String(serial.prefix(4)).uppercased()
        let target: FirmwareProfile?
        switch code {
        case "0WDA": target = .untested
        case "4LDA", "4LDB": target = .mz3_30
        case "36DC": target = .fz330
        case "0MDA": target = .cz90
        case "2PDE": target = .mzmix25
        case "1RDA", "1RDF": target = .mmax2
        case "0KDK": target = .f2z110
        default: target = nil
        }
        if let target, target != profile {
            profile = target
            persistProfile()
            appendLog("[MODEL] 根据 SN 前缀 \(code) 自动切换方案：\(target.rawValue)")
        }
    }

    // MARK: - 认证

    func loginWithSavedKey() {
        guard let identity, let device = connectedDeviceID else { return }
        guard connected else {
            alert = AlertState(title: "连接已断开", message: "请重新连接车辆后再认证。")
            return
        }
        client.cancelPendingRequest()
        guard let key = keyStore.load(for: device) else {
            alert = AlertState(title: "没有本机密钥", message: "这台手机没有保存该车辆的 BLE 密钥，请先执行临时配对。")
            return
        }
        status = "正在使用本机保存的密钥认证…"
        Task {
            do {
                try await client.login(key: key)
                if let device = connectedDeviceID { keyStore.touch(for: device) }
                refreshSavedKeys()
                authenticated = true
                status = "认证成功，可以执行固件操作"
                appendLog("[AUTH] 使用本机密钥完成认证")
            } catch {
                authenticated = false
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
        guard identity != nil, !busy else { return }
        confirm = ConfirmState(
            title: "确认临时配对",
            message: "配对会更新车辆保存的 BLE 密钥，需要在 60 秒内按下车辆按键确认。成功后密钥保存在本机 Keychain。",
            confirmLabel: "开始配对",
            destructive: false,
            onConfirm: { [weak self] in self?.executePairing() }
        )
    }

    private func executePairing() {
        guard let device = connectedDeviceID, let identity else { return }
        busy = true
        status = "正在准备临时配对…"
        Task {
            UIApplication.shared.isIdleTimerDisabled = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            defer {
                busy = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                let key = try await client.pair()
                keyStore.save(key, name: deviceTitle, serial: identity.serial, for: device)
                refreshSavedKeys()
                hasSavedKey = true
                authenticated = true
                status = "配对成功，密钥已保存到 Keychain"
                appendLog("[PAIR] 临时配对成功，密钥已写入 Keychain")
                alert = AlertState(title: "配对成功", message: "车辆密钥已保存。下次连接会自动使用本机密钥认证。")
            } catch {
                status = error.localizedDescription
                appendLog("[PAIR] 失败：\(error.localizedDescription)")
                alert = AlertState(title: "配对失败", message: error.localizedDescription)
            }
        }
    }

    func forgetKey() {
        guard let device = connectedDeviceID else { return }
        keyStore.delete(for: device)
        hasSavedKey = false
        refreshSavedKeys()
        appendLog("[KEY] 已删除本机保存的配对密钥")
    }

    func refreshSavedKeys() {
        savedKeys = keyStore.all()
    }

    func deleteSavedKey(_ key: SavedKey) {
        keyStore.delete(for: key.id)
        if key.id == connectedDeviceID { hasSavedKey = false }
        refreshSavedKeys()
    }

    func deleteAllSavedKeys() {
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

    func verifyProfile() {
        let assets = [
            FirmwareCatalog.stock(for: profile),
            FirmwareCatalog.speed(for: profile),
            FirmwareCatalog.voltage(for: profile, stock: true),
            FirmwareCatalog.voltage(for: profile, stock: false),
            FirmwareCatalog.rescue(for: profile),
            FirmwareCatalog.tft(for: profile),
        ].compactMap { $0 }

        checks = [:]
        for asset in assets { checks[asset.fileName] = "校验中…" }
        Task {
            let results = await Task.detached(priority: .utility) { () -> [String: String] in
                var output: [String: String] = [:]
                for asset in assets {
                    do {
                        _ = try FirmwareCatalog.load(asset)
                        output[asset.fileName] = "OK"
                    } catch {
                        output[asset.fileName] = error.localizedDescription
                    }
                }
                return output
            }.value
            self.checks = results
        }
    }

    func requestWrite(_ kind: WriteKind) {
        guard selfTestOK == true else {
            alert = AlertState(
                title: "请先运行协议自检",
                message: "在「关于」卡片里点「协议自检」，TEA / 初帧 / 会话帧三项全部通过后才允许写入固件。\n\n没有通过就写入，等于拿仪表赌密码学移植是否正确。"
            )
            return
        }
        guard authenticated else {
            alert = AlertState(title: "尚未认证", message: "请先完成 Encryption2 认证，再执行固件写入。")
            return
        }
        guard !busy else { return }
        let request = kind.describe(profile: profile,
                                    customDIS: customDIS,
                                    customTFT: customTFT)
        confirm = ConfirmState(
            title: "确认写入：\(request.title)",
            message: request.message,
            confirmLabel: "继续",
            destructive: true,
            onConfirm: { [weak self] in
                guard let self else { return }
                self.confirm = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    self.confirm = ConfirmState(
                        title: "二次确认",
                        message: "写入前请确认目标车型为【\(self.profile.rawValue)】，车辆电量充足且不要断电。写错板型或断电可能导致仪表无法启动。",
                        confirmLabel: "确认写入",
                        destructive: true,
                        onConfirm: { [weak self] in self?.executeWrite(kind) }
                    )
                }
            }
        )
    }

    private func executeWrite(_ kind: WriteKind) {
        guard !busy else { return }
        busy = true
        progress = 0
        otaStartedAt = Date()
        otaLastAt = nil
        otaLastPacket = 0
        otaMsPerPacket = 0
        progressDetail = "固件已校验，准备写入 · 剩余时间计算中"
        stage = "准备固件…"
        appendLog("===== 开始写入 \(kind.logTitle) =====")
        Task {
            UIApplication.shared.isIdleTimerDisabled = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            defer {
                busy = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                let firmware = try kind.loadData(profile: profile,
                                                 customDIS: customDIS,
                                                 customTFT: customTFT)
                appendLog("[FW] \(kind.logTitle) size=\(firmware.count) sha256=\(sha256Hex(firmware).prefix(16))…")
                let onStage: (String) -> Void = { [weak self] text in
                    Task { @MainActor in
                        self?.stage = text
                        self?.appendLog("[OTA] \(text)")
                    }
                }
                let onProgress: (Int, Int, Int) -> Void = { [weak self] percent, index, total in
                    Task { @MainActor in
                        guard let self else { return }
                        self.progress = Double(percent) / 100
                        self.updateOTAETA(packetIndex: index, packetCount: total, percent: percent)
                    }
                }
                switch kind {
                case .tftStock, .customTFT:
                    try await client.writeTFT(firmware: firmware, onStage: onStage, onProgress: onProgress)
                default:
                    try await client.writeDIS(firmware: firmware, onStage: onStage, onProgress: onProgress)
                }
                progress = 1
                stage = "写入完成"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                status = "固件写入完成"
                appendLog("===== 写入完成 =====")
            } catch {
                stage = "写入失败"
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                status = error.localizedDescription
                appendLog("===== 写入失败：\(error.localizedDescription) =====")
                alert = AlertState(title: "写入中断", message: error.localizedDescription)
            }
        }
    }

    func setHandleLight(_ color: Color) {
        guard authenticated, !busy else { return }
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
            progressDetail = "\(packetIndex)/\(packetCount) 包 · 100% · 预计剩余 00:00"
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

    func runSelfTest() {
        selfTestLines = ["正在运行…"]
        selfTestOK = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ProtocolSelfTest.run()
            }.value
            selfTestLines = result.lines
            selfTestOK = result.passed
            appendLog("[SELFTEST] \(result.passed ? "PASS" : "FAIL") · " + result.lines.joined(separator: " | "))
        }
    }

    // MARK: - 油门爆闪

    func readThrottle() {
        guard authenticated, !throttleBusy else { return }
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
        guard authenticated, !throttleBusy else { return }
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
        guard authenticated, !throttleBusy else { return }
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
        guard authenticated, !throttleBusy else { return }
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
            self.lighting = try await self.client.readLighting()
            self.lightingLoaded = true
        }
    }

    func writeLighting() {
        guard lightingLoaded else {
            alert = AlertState(title: "请先读取灯效", message: "不先读一遍就写入，会把另一组灯效覆盖成默认值。")
            return
        }
        runExtra("写入灯效") { self.lighting = try await self.client.writeLighting(self.lighting) }
    }

    func resetLighting() {
        runExtra("恢复默认灯效") {
            self.lighting = try await self.client.resetLighting()
            self.lightingLoaded = true
        }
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

    func writePowerPeak() {
        runExtra("写入功率峰值设置") {
            self.powerPeak = try await self.client.writePowerPeak(self.powerPeakSettings)
        }
    }

    func clearPowerPeak() {
        runExtra("清除功率峰值") { self.powerPeak = try await self.client.clearPowerPeak() }
    }

    var powerPeakSettings: PowerPeak.Settings {
        powerPeak?.settings ?? .default
    }

    func setPowerPeakEnabled(_ value: Bool) {
        var s = powerPeakSettings; s.enabled = value
        powerPeak = PowerPeak.Snapshot(settings: s, flags: powerPeak?.flags ?? 0,
                                       raw: powerPeak?.raw ?? 0, peak: powerPeak?.peak ?? 0,
                                       percent: powerPeak?.percent ?? 0, tick: powerPeak?.tick ?? 0)
    }

    func setPowerPeakThreshold(_ value: Int) {
        var s = powerPeakSettings; s.thresholdPercent = max(0, min(100, value))
        powerPeak = PowerPeak.Snapshot(settings: s, flags: powerPeak?.flags ?? 0,
                                       raw: powerPeak?.raw ?? 0, peak: powerPeak?.peak ?? 0,
                                       percent: powerPeak?.percent ?? 0, tick: powerPeak?.tick ?? 0)
    }

    func setPowerPeakColor(_ color: Color) {
        var s = powerPeakSettings
        s.red = channel(color, 0); s.green = channel(color, 1); s.blue = channel(color, 2)
        powerPeak = PowerPeak.Snapshot(settings: s, flags: powerPeak?.flags ?? 0,
                                       raw: powerPeak?.raw ?? 0, peak: powerPeak?.peak ?? 0,
                                       percent: powerPeak?.percent ?? 0, tick: powerPeak?.tick ?? 0)
    }

    private func channel(_ color: Color, _ index: Int) -> Int {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let value = [r, g, b][max(0, min(2, index))]
        return Int((value * 255).rounded())
    }

    private func runExtra(_ title: String, _ action: @escaping () async throws -> Void) {
        guard authenticated, !extraBusy else { return }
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

    // MARK: - MZ3 速度显示

    func readMz3Speed() {
        guard authenticated, !extraBusy else { return }
        extraBusy = true
        Task {
            defer { extraBusy = false }
            do {
                mz3Toggle = try await client.readMz3SpeedUnlock()
                let state = mz3Toggle?.unlocked == true ? "已解锁" : "已锁定"
                status = "MZ3 速度显示：\(state)"
                appendLog("[0xFE] 读取成功：\(state)（raw 0x\(String(format: "%04X", mz3Toggle?.raw ?? 0))）")
            } catch {
                status = error.localizedDescription
                appendLog("[0xFE] 读取失败：\(error.localizedDescription)")
            }
        }
    }

    func setMz3Speed(_ unlock: Bool) {
        guard authenticated, !extraBusy else { return }
        extraBusy = true
        Task {
            defer { extraBusy = false }
            do {
                mz3Toggle = try await client.setMz3SpeedUnlock(unlock)
                status = unlock ? "已切换为解锁" : "已切换为锁定"
                appendLog("[0xFE] 写入成功：\(unlock ? "解锁" : "锁定")")
            } catch {
                status = error.localizedDescription
                appendLog("[0xFE] 写入失败：\(error.localizedDescription)")
                alert = AlertState(title: "切换失败", message: error.localizedDescription)
            }
        }
    }

    // MARK: - 紧急制动双闪

    /// 用功率负值（回馈制动）当紧急制动的判据；触发时把行车灯切成红色爆闪，随后恢复。
    func setEmergencyEnabled(_ on: Bool) {
        emergencyEnabled = on
        if on {
            startEmergencyMonitor()
        } else {
            stopEmergencyMonitor()
            emergencyState = "未启用"
        }
    }

    private func startEmergencyMonitor() {
        emergencyTask?.cancel()
        guard authenticated else {
            emergencyState = "请先完成认证"
            return
        }
        emergencyState = "监测中"
        appendLog("[EBS] 紧急制动双闪监测启动，阈值 raw ≤ -\(emergencyThreshold)")
        emergencyTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.emergencyEnabled || !self.authenticated || !self.connected {
                    await MainActor.run { self.emergencyState = "已停止" }
                    return
                }
                if self.busy || self.emergencyFlashing {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                do {
                    let snap = try await self.client.readPowerPeak()
                    if snap.hasRaw {
                        await MainActor.run {
                            self.emergencyState = "监测中 · raw \(snap.raw) · 峰值 \(snap.peak)"
                        }
                        self.emergencySamples += 1
                        if self.emergencyMinRaw == nil || snap.raw < self.emergencyMinRaw! {
                            self.emergencyMinRaw = snap.raw
                        }
                        if snap.raw <= -abs(self.emergencyThreshold) {
                            self.triggerEmergencyFlash(raw: snap.raw, manual: false)
                        }
                    }
                } catch {
                    await MainActor.run { self.emergencyState = "读取失败，重试中" }
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func stopEmergencyMonitor() {
        emergencyTask?.cancel()
        emergencyTask = nil
    }

    func resetEmergencyStats() {
        emergencyMinRaw = nil
        emergencySamples = 0
    }

    func triggerEmergencyFlash(raw: Int, manual: Bool = false) {
        guard !emergencyFlashing else { return }
        if !manual, let until = emergencyCooldownUntil, Date() < until { return }
        emergencyFlashing = true
        emergencyLastTrigger = Date()
        appendLog(manual
                  ? "[EBS] 手动试闪（验证灯效）"
                  : "[EBS] 检测到紧急制动（raw \(raw)），触发双闪")
        Task {
            defer {
                emergencyFlashing = false
                emergencyCooldownUntil = Date().addingTimeInterval(5)
            }
            do {
                let saved = try await client.readLighting()
                lightingBackup = saved
                var flash = saved
                var running = flash.running
                running.mode = LightingProtocol.strobe
                running.red = 255; running.green = 20; running.blue = 20
                flash.running = running
                _ = try await client.writeLighting(flash)
                status = manual ? "已试闪一次" : "紧急制动双闪已触发"
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if let backup = lightingBackup {
                    _ = try await client.writeLighting(backup)
                    appendLog("[EBS] 灯效已恢复")
                }
            } catch {
                appendLog("[EBS] 触发失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 日志

    func appendLog(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        logLines.append("[\(formatter.string(from: Date()))] \(text)")
        if logLines.count > 400 {
            logLines.removeFirst(logLines.count - 400)
        }
    }

    func clearLog() { logLines.removeAll() }
}

// MARK: - 写入类型

enum WriteKind {
    case disStock
    case disSpeed
    case disVoltageStock
    case disVoltageUnlock
    case disRescue
    case lightingFirmware
    case mz3SpeedToggleFirmware
    case mz3TftEgg
    case tftStock
    case customDIS
    case customTFT

    var logTitle: String {
        switch self {
        case .disStock: return "DIS 原厂"
        case .disSpeed: return "DIS 显示解锁"
        case .disVoltageStock: return "DIS 原厂 + 时间电压"
        case .disVoltageUnlock: return "DIS 显示解锁 + 时间电压"
        case .disRescue: return "DIS F2Z 救砖"
        case .lightingFirmware: return "灯效固件 v7"
        case .mz3SpeedToggleFirmware: return "MZ3 可控速度显示固件"
        case .mz3TftEgg: return "MZ3 TFT 彩蛋版"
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
            let asset = FirmwareCatalog.stock(for: profile)
            return Description(title: asset.label,
                               message: "\(asset.fileName)\nsize \(asset.size)\n\n将写入 DIS 板（0x01）。")
        case .disSpeed:
            let asset = FirmwareCatalog.speed(for: profile)
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\(asset.thirdParty ? "⚠️ 第三方用户上传固件，请自行确认来源。\n" : "")"
                    + "只改写显示/限速相关数据，需自行承担合规与安全风险。"
            )
        case .disVoltageStock, .disVoltageUnlock:
            let stock = (self == .disVoltageStock)
            let asset = FirmwareCatalog.voltage(for: profile, stock: stock)
            return Description(title: asset?.label ?? "时间电压固件",
                               message: "\(asset?.fileName ?? "")\n\nV1 使用原电压源 0xB1；V2 使用与保护板一致的 0x33。")
        case .mz3SpeedToggleFirmware:
            let asset = FirmwareCatalog.mz3SpeedToggle
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n刷入后才能在「MZ3 速度显示」里切换开关。"
            )
        case .mz3TftEgg:
            let asset = FirmwareCatalog.mz3TftEgg
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\nMZ3 30 的 TFT 彩蛋固件（上游 2.8.2）。"
            )
        case .lightingFirmware:
            let asset = FirmwareCatalog.lightingFirmware
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n仅适用于 MZMIX2024 的 DIS v601。写入后 DIS 才支持 F2/F3 的灯光设置命令。"
            )
        case .disRescue:
            let asset = FirmwareCatalog.rescue(for: profile) ?? FirmwareCatalog.f2zRescue
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n仅用于 F2Z 被 MZ2024 DIS 引导层拒绝 raw F2ZVCU 的情况。\n外层是 RAW MZMIXVC1，内部 F2Z v865 载荷不变。"
            )
        case .tftStock:
            let asset = FirmwareCatalog.tft(for: profile) ?? FirmwareCatalog.tftStock
            return Description(title: asset.label,
                               message: "\(asset.fileName)\nsize \(asset.size)\n\n将写入 TFT 板（0x23），耗时较长，请保持仪表供电。")
        case .customDIS:
            return Description(title: "自定义 DIS：\(customDIS?.name ?? "")",
                               message: "\(customDIS?.size ?? 0) 字节\nSHA-256 \(customDIS?.sha256.prefix(16) ?? "")…")
        case .customTFT:
            return Description(title: "自定义 TFT：\(customTFT?.name ?? "")",
                               message: "\(customTFT?.size ?? 0) 字节\nSHA-256 \(customTFT?.sha256.prefix(16) ?? "")…")
        }
    }

    func loadData(profile: FirmwareProfile, customDIS: CustomFirmware?, customTFT: CustomFirmware?) throws -> Data {
        switch self {
        case .disStock: return try FirmwareCatalog.load(FirmwareCatalog.stock(for: profile))
        case .disSpeed: return try FirmwareCatalog.load(FirmwareCatalog.speed(for: profile))
        case .disVoltageStock:
            guard let asset = FirmwareCatalog.voltage(for: profile, stock: true) else {
                throw BLEError.message("当前型号没有时间电压固件")
            }
            return try FirmwareCatalog.load(asset)
        case .disVoltageUnlock:
            guard let asset = FirmwareCatalog.voltage(for: profile, stock: false) else {
                throw BLEError.message("当前型号没有时间电压固件")
            }
            return try FirmwareCatalog.load(asset)
        case .mz3SpeedToggleFirmware:
            return try FirmwareCatalog.load(FirmwareCatalog.mz3SpeedToggle)
        case .mz3TftEgg:
            return try FirmwareCatalog.load(FirmwareCatalog.mz3TftEgg)
        case .lightingFirmware:
            return try FirmwareCatalog.load(FirmwareCatalog.lightingFirmware)
        case .disRescue:
            guard let asset = FirmwareCatalog.rescue(for: profile) else {
                throw BLEError.message("当前型号没有救砖固件")
            }
            return try FirmwareCatalog.load(asset)
        case .tftStock:
            guard let asset = FirmwareCatalog.tft(for: profile) else {
                throw BLEError.message("当前型号没有 TFT 内置固件")
            }
            return try FirmwareCatalog.load(asset)
        case .customDIS:
            guard let customDIS else { throw BLEError.message("尚未选择自定义 DIS 文件") }
            return customDIS.data
        case .customTFT:
            guard let customTFT else { throw BLEError.message("尚未选择自定义 TFT 文件") }
            return customTFT.data
        }
    }
}

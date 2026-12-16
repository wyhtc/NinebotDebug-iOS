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
    @Published var pBreathe = (r: PBreathe.defaultRed, g: PBreathe.defaultGreen, b: PBreathe.defaultBlue)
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
        stopKeepAlive()
        client.disconnect()
        connected = false
        authenticated = false
        lightingFirmwareReady = nil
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
        case "0WDA": target = .mzmix2024
        case "4LDA", "4LDB": target = .mz3_30
        case "36DC": target = .fz330
        case "0MDA": target = .cz90
        case "36DB": target = .fz3_110
        case "2VDA": target = .mmax110mk2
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
                probeLightingFirmware()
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
                // 刷写会重启仪表，RAM 里的 F7 状态会清零。
                // 写入前先悄悄读一次当前 F7，若为开启则记下来，重连后自动恢复。
                // 注：刷的是带解锁的灯效固件时，固件开机即自动恢复开启，这里再写一次只是幂等兜底。
                if displayCapEnabled == nil, authenticated {
                    displayCapEnabled = try? await client.readDisplayCap()
                }

                let firmware = try kind.loadData(profile: profile,
                                                 customDIS: customDIS,
                                                 customTFT: customTFT)
                appendLog("[FW] \(kind.logTitle) size=\(firmware.count) sha256=\(sha256Hex(firmware).prefix(16))…")
                let onStage: (String) -> Void = { [weak self] text in
                    Task { @MainActor in
                        if self?.stage != text { self?.stage = text }
                        self?.appendLog("[OTA] \(text)")
                    }
                }
                let onProgress: (Int, Int, Int) -> Void = { [weak self] percent, index, total in
                    Task { @MainActor in
                        guard let self else { return }
                        let next = Double(percent) / 100
                        if abs(next - self.progress) >= 0.005 { self.progress = next }
                        self.updateOTAETA(packetIndex: index, packetCount: total, percent: percent)
                    }
                }
                switch kind {
                case .tftStock, .customTFT, .tftPowerPanel, .tftNosV38, .tftNosV39, .tftNosV42, .tftNosV43, .tftNosV44, .tftNosV45, .tftNosV47:
                    try await client.writeTFT(firmware: firmware, onStage: onStage, onProgress: onProgress)
                default:
                    try await client.writeDIS(firmware: firmware, onStage: onStage, onProgress: onProgress)
                }
                progress = 1
                stage = "写入完成"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                status = "固件写入完成"
                appendLog("===== 写入完成 =====")
                // 原厂固件里 F7 只存在仪表 RAM，刷写重启后会自动回到「已关闭」；
                // 刷带解锁的灯效固件时固件会自己恢复，这里补发一次 F7 开启仍然安全（幂等），
                // 实测刷完 v14 后速度又会卡在 25，所以无论刷之前是什么状态，
                // 刷完重连后都主动补发一次 F7 开启（不支持 F7 的固件会静默失败）。
                if autoDisplayCapAfterOTA || displayCapEnabled == true {
                    pendingDisplayCapRestore = true
                    displayCapEnabled = nil
                    appendLog("[F7] 已安排：重连后自动开启显示修复（解除 25 km/h 上限）")
                } else {
                    displayCapEnabled = nil
                    appendLog("[F7] 刷写后自动解除上限已关闭，不自动开启")
                }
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
        guard throttleLoaded else {
            alert = AlertState(title: "请先读取油门设置",
                               message: "不先读取就写入，会覆盖车端已有的阈值与校准值。先点「读取设置」。")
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
        guard authenticated, !throttleBusy else { return }
        guard throttleLoaded else {
            alert = AlertState(title: "请先读取油门设置", message: "先点「读取设置」再决定是否恢复默认。")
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

    func probeLightingFirmware() {
        guard authenticated else { return }
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.client.probeLightingFirmware()
            await MainActor.run { self.lightingFirmwareReady = ok }
            self.appendLog(ok ? "[EBS] 灯效协议可用（DIS v14）" : "[EBS] 未检测到灯效固件 v14")
            self.restoreDisplayCapIfNeeded()
        }
    }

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

    func setLightingSecondColor(zone: Int, color: Color) {
        var state = lighting.state(zone)
        state.secondRed = channel(color, 0)
        state.secondGreen = channel(color, 1)
        state.secondBlue = channel(color, 2)
        lighting = lighting.with(state)
    }

    func setLightingStrobeHz(zone: Int, hz: Int) {
        var state = lighting.state(zone)
        state.strobeHz = max(LightingProtocol.minStrobeHz, min(LightingProtocol.maxStrobeHz, hz))
        lighting = lighting.with(state)
    }

    // MARK: - 显示修复（F7）
    @Published var displayCapEnabled: Bool?
    /// 刷写前 F7 是开启状态时记下，仪表重启并重新认证后自动重新开启
    @Published var pendingDisplayCapRestore = false
    /// 刷写后是否自动解除 25 km/h 上限（默认开；可在「关于」关闭）
    @Published var autoDisplayCapAfterOTA: Bool =
        UserDefaults.standard.object(forKey: "ninebot.autoDisplayCap") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoDisplayCapAfterOTA, forKey: "ninebot.autoDisplayCap") }
    }

    /// 刷写后重新认证时，自动把 F7 显示修复恢复为开启
    func restoreDisplayCapIfNeeded() {
        guard pendingDisplayCapRestore, authenticated else { return }
        pendingDisplayCapRestore = false
        Task { [weak self] in
            guard let self else { return }
            do {
                let actual = try await self.client.setDisplayCap(true)
                await MainActor.run { self.displayCapEnabled = actual }
                self.appendLog(actual ? "[F7] 已自动恢复显示修复（不限 25 km/h）" : "[F7] 自动恢复未生效")
            } catch {
                self.appendLog("[F7] 自动恢复失败：\(error.localizedDescription)")
            }
        }
    }

    func readDisplayCap() {
        runExtra("读取显示修复") { self.displayCapEnabled = try await self.client.readDisplayCap() }
    }

    func setDisplayCap(_ enabled: Bool) {
        runExtra(enabled ? "开启显示修复" : "关闭显示修复") {
            self.displayCapEnabled = try await self.client.setDisplayCap(enabled)
        }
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
        guard powerPeak != nil else {
            alert = AlertState(title: "请先读取功率峰值",
                               message: "不先读取就写入，会覆盖车端已有的阈值、灯效与颜色。先点「读取」。")
            return
        }
        runExtra("写入功率峰值设置") {
            self.powerPeak = try await self.client.writePowerPeak(self.powerPeakSettings)
        }
    }

    func clearPowerPeak() {
        runExtra("清除功率峰值") {
            self.powerPeak = try await self.client.clearPowerPeak()
            self.alert = AlertState(title: "峰值已清零",
                                    message: "请拧一次全油门，让仪表按当前电量重新学习峰值，然后点「读取」确认。")
        }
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

    func setPowerPeakMode(_ mode: Int) {
        var s = powerPeakSettings; s.mode = mode
        rebuildPowerPeak(s)
    }

    func setPowerPeakSecondColor(_ color: Color) {
        var s = powerPeakSettings
        s.secondRed = channel(color, 0); s.secondGreen = channel(color, 1); s.secondBlue = channel(color, 2)
        rebuildPowerPeak(s)
    }

    func setPowerPeakStrobeHz(_ hz: Int) {
        var s = powerPeakSettings
        s.strobeHz = max(LightingProtocol.minStrobeHz, min(LightingProtocol.maxStrobeHz, hz))
        rebuildPowerPeak(s)
    }

    private func rebuildPowerPeak(_ settings: PowerPeak.Settings) {
        powerPeak = PowerPeak.Snapshot(settings: settings, flags: powerPeak?.flags ?? 0,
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

    // MARK: - 保活

    private var keepAliveTask: Task<Void, Never>?

    /// 连接期间每 60 秒读一次功率峰值，避免 iOS 因长时间无通信断开链路
    func startKeepAlive() {
        stopKeepAlive()
        guard authenticated else { return }
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, self.connected, self.authenticated else { return }
                if self.busy { continue }
                _ = try? await self.client.readPowerPeak()
            }
        }
        appendLog("[BLE] 保活已开启（60 秒）")
    }

    func stopKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
    }

    // MARK: - 调试台

    /// 原样发送一帧明文（以 5A A5 开头），返回车端回应
    func sendDebugFrame() {
        guard authenticated, !debugBusy else { return }
        guard let frame = Self.parseHex(debugHex), frame.count >= 7,
              frame[frame.startIndex] == 0x5A, frame[frame.startIndex + 1] == 0xA5 else {
            alert = AlertState(title: "帧格式不对", message: "需要以 5A A5 开头的完整帧，十六进制。")
            return
        }
        let declared = Int(frame[frame.startIndex + 2])
        if frame.count != 7 + declared {
            alert = AlertState(title: "长度字段不一致",
                               message: "第 3 字节写的是 \(declared)，按规则整帧应为 \(7 + declared) 字节，但输入了 \(frame.count) 字节。")
            return
        }
        debugBusy = true
        let header = (frame[3], frame[5], frame[6])
        Task {
            defer { debugBusy = false }
            do {
                let reply = try await client.sendPlain(frame, timeout: 4) { candidate in
                    candidate.count >= 7
                        && candidate[3] != header.0
                        && candidate[5] == header.1 + 3
                }
                debugReply = reply.map { String(format: "%02X", $0) }.joined()
                appendLog("[DBG] TX \(debugHex.uppercased())")
                appendLog("[DBG] RX \(debugReply)")
            } catch {
                debugReply = ""
                status = error.localizedDescription
                appendLog("[DBG] 失败：\(error.localizedDescription)")
            }
        }
    }

    /// 读某个板/模块的一个寄存器
    func readDebugRegister() {
        guard let index = UInt8(debugIndex, radix: 16) else {
            alert = AlertState(title: "索引无效", message: "请输入 00–FF 的十六进制。")
            return
        }
        debugHex = String(format: "5AA5013E%02X01%02X02", debugModule, index)
        sendDebugFrame()
    }

    private static func parseHex(_ text: String) -> Data? {
        let cleaned = text.filter { $0.isHexDigit }
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var data = Data()
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }

    // MARK: - 电池容量（BFG 计量模块）

    private static let bfgReadProfile = Data([0x5A, 0xA5, 0x01, 0x3E, 0x10, 0x01, 0x00, 0x02])

    private func bfgProfileByte(voltage: Int, ah: Double) -> Int? {
        let code = BfgProfileCatalog.voltageCode(voltage)
        for index in 0...0xF {
            let value = (index << 4) | code
            if abs(Double(BfgProfileCatalog.expectedCore(value)) / 1000.0 - ah) < 0.01 {
                return value
            }
        }
        return nil
    }

    func readBatteryCapacity() {
        guard authenticated, !batteryBusy else { return }
        batteryBusy = true
        Task {
            defer { batteryBusy = false }
            do {
                let reply = try await client.sendPlain(Self.bfgReadProfile) { frame in
                    frame.count >= 8 && frame[3] == 0x10 && frame[5] == 0x04 && frame[6] == 0x00
                }
                let raw = Int(reply[7])
                batteryProfile = raw
                batteryOriginal = raw
                batteryVoltage = BfgProfileCatalog.nominalVoltage(raw)
                let ah = Double(BfgProfileCatalog.expectedCore(raw)) / 1000.0
                if ah > 0 { batteryCapacityAh = ah }
                status = "电池容量：\(batteryVoltage)V · \(String(format: "%.1f", ah))Ah（0x\(String(format: "%02X", raw))）"
                appendLog("[BFG] 读取 Profile=0x\(String(format: "%02X", raw)) → \(batteryVoltage)V \(String(format: "%.1f", ah))Ah")
            } catch {
                status = error.localizedDescription
                appendLog("[BFG] 读取失败：\(error.localizedDescription)")
            }
        }
    }

    func confirmBatteryWrite() {
        guard let target = bfgProfileByte(voltage: batteryVoltage, ah: batteryCapacityAh) else {
            alert = AlertState(title: "组合无效", message: "该电压下没有对应的容量档。")
            return
        }
        confirm = ConfirmState(
            title: "写入电池容量",
            message: "将写入 \(batteryVoltage)V · \(String(format: "%.1f", batteryCapacityAh))Ah（0x\(String(format: "%02X", target))）。\n\n档位与电池实际容量不符会让电量、续航与充电指示失真。确认继续？",
            confirmLabel: "写入",
            destructive: false,
            onConfirm: { self.writeBatteryCapacity() }
        )
    }

    func writeBatteryCapacity() {
        guard authenticated, !batteryBusy else { return }
        guard let target = bfgProfileByte(voltage: batteryVoltage, ah: batteryCapacityAh) else {
            alert = AlertState(title: "组合无效", message: "该电压下没有对应的容量档。")
            return
        }
        batteryBusy = true
        Task {
            defer { batteryBusy = false }
            do {
                var frame = Data([0x5A, 0xA5, 0x01, 0x3E, 0x10, 0x02, 0x00])
                frame.append(UInt8(target))
                _ = try await client.sendPlain(frame, match: { f in
                    f.count >= 7 && f[3] == 0x10 && f[5] == 0x05
                })
                appendLog("[BFG] 写入 Profile=0x\(String(format: "%02X", target))，回读校验…")
                try? await Task.sleep(nanoseconds: 150_000_000)
                let reply = try await client.sendPlain(Self.bfgReadProfile) { f in
                    f.count >= 8 && f[3] == 0x10 && f[5] == 0x04 && f[6] == 0x00
                }
                let raw = Int(reply[7])
                batteryProfile = raw
                if raw == target {
                    status = "电池容量已写入并校验通过"
                    appendLog("[BFG] 回读一致：0x\(String(format: "%02X", raw))")
                } else {
                    alert = AlertState(title: "校验不一致",
                                       message: "写入 0x\(String(format: "%02X", target))，回读 0x\(String(format: "%02X", raw))。可能该板型不接受这一档。")
                }
            } catch {
                status = error.localizedDescription
                alert = AlertState(title: "写入失败", message: error.localizedDescription)
            }
        }
    }

    func restoreBatteryCapacity() {
        guard let original = batteryOriginal else {
            alert = AlertState(title: "没有可恢复的值", message: "先点一次「读取」。")
            return
        }
        batteryVoltage = BfgProfileCatalog.nominalVoltage(original)
        batteryCapacityAh = Double(BfgProfileCatalog.expectedCore(original)) / 1000.0
        writeBatteryCapacity()
    }

    // MARK: - 应用内更新检查

    /// 自己仓库（test 分支出的预发布包就在这里）
    private static let updateRepo = "wyhtc/NinebotDebug-iOS"

    /// 查询自己仓库最新的 test 预发布包（tag: test-v<版本>-b<build>）。
    /// 版本号或 build 号更新就提示去下载——上游改了灯效固件、自动重出的新包也能被提示到。
    /// 官方 Release 是原厂固件，不提示，避免把魔改版覆盖掉。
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

    /// test-v2.9.0.142-b14200002 -> 2.9.0.142
    private static func versionFromTestTag(_ tag: String) -> String {
        var s = tag
        if s.hasPrefix("test-") { s.removeFirst(5) }
        if s.hasPrefix("v") { s.removeFirst(1) }
        if let r = s.range(of: "-b") { s = String(s[..<r.lowerBound]) }
        return s
    }

    /// test-v2.9.0.142-b14200002 -> 14200002
    private static func buildFromTestTag(_ tag: String) -> Int {
        guard let r = tag.range(of: "-b") else { return 0 }
        return Int(tag[r.upperBound...]) ?? 0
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

    /// 2.9.0.141 这种 4 段版本号逐段比较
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

    // MARK: - 日志

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private var pendingLogs: [String] = []
    private var logFlushScheduled = false

    /// 缓冲日志：BLE 每秒可能来几十帧，逐条 publish 会让整个 Form 反复重绘，滑动就会卡
    func appendLog(_ text: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.appendLog(text) }
            return
        }
        let line = "[\(Self.logTimeFormatter.string(from: Date()))] \(text)"
        pendingLogs.append(line)
        guard !logFlushScheduled else { return }
        logFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.logFlushScheduled = false
            guard !self.pendingLogs.isEmpty else { return }
            var merged = self.logLines
            merged.append(contentsOf: self.pendingLogs)
            self.pendingLogs.removeAll(keepingCapacity: true)
            if merged.count > 400 { merged.removeFirst(merged.count - 400) }
            self.logLines = merged
        }
    }

    func clearLog() { logLines.removeAll() }
}

// MARK: - 写入类型

enum WriteKind {
    case disStock
    case disSpeed
    case disRescue
    case nzmixBoost
    case lightingFirmware
    case lightingV5
    case mz3SpeedToggleFirmware
    case mz3TftEgg
    case tftPowerPanel
    case tftNosV38
    case tftNosV39
    case tftNosV42
    case tftNosV43
    case tftNosV44
    case tftNosV45
    case tftNosV47
    case tftStock
    case customDIS
    case customTFT

    var logTitle: String {
        switch self {
        case .disStock: return "DIS 原厂"
        case .disSpeed: return "DIS 显示解锁"
        case .disRescue: return "DIS F2Z 救砖"
        case .nzmixBoost: return "NZMIX 加速爆闪"
        case .lightingFirmware: return "灯效固件 v14"
        case .lightingV5: return "灯效解锁 v5（测试）"
        case .mz3SpeedToggleFirmware: return "MZ3 可控速度显示固件"
        case .mz3TftEgg: return "MZ3 TFT 彩蛋版"
        case .tftPowerPanel: return "TFT 功率面板 v17"
        case .tftNosV38: return "TFT 氮气卡片 v38"
        case .tftNosV39: return "TFT 氮气探针 v39"
        case .tftNosV42: return "TFT 氮气卡片 v42"
        case .tftNosV43: return "TFT 氮气卡片 v43"
        case .tftNosV44: return "TFT 氮气卡片 v44"
        case .tftNosV45: return "TFT 氮气卡片 v45"
        case .tftNosV47: return "TFT 氮气卡片 v47"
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
        case .mz3SpeedToggleFirmware:
            let asset = FirmwareCatalog.mz3SpeedToggle
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n刷入后才能在「MZ3 速度显示」里切换开关。"
            )
        case .tftPowerPanel:
            let asset = FirmwareCatalog.mzMixPowerPanelV17
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\nMZ MIX 2024 的 TFT 电压/电流/功率面板（上游 2.8.5）。"
            )
        case .tftNosV38:
            let asset = FirmwareCatalog.mzMixNosV38
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "v17 功率面板 + 原生 NOS 氮气卡片（100% → 消耗 → 冷却回充）\n"
                    + "阈值 5200W，进入后同样要求 5200W 以上才继续消耗。\n\n"
                    + "✅ 已真机验证可正常启动、氮气栏正常出现。\n"
                    + "⚠️ 实测氮气稳态约 5.1kW，会卡在 5200W 阈值线上，气条只跳一格就停 —— 建议直接用 v42。"
            )
        case .tftNosV42:
            let asset = FirmwareCatalog.mzMixNosV42
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "在 v38 基础上把「进入」和「保持」拆开：\n"
                    + "· 进入：连续 3 帧 > 5200W（滤掉起步/上坡单帧冲高，日常不误吞）\n"
                    + "· 保持：> 5000W 就继续消耗（抵消大电流电压 sag，稳态 5.1kW 也能一路掉）\n\n"
                    + "仿真：100% → 0 用时 303 帧 ≈ 15.2s；冷却 45s 回满。\n"
                    + "日常满把 4.8kW 恒 100% 不动；单帧瞬冲 5.3kW 也不会误触发。"
            )
        case .tftNosV43:
            let asset = FirmwareCatalog.mzMixNosV43
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "v38 的单帧进入 + 保持线 5200W → 5000W（只此一处改动）。\n\n"
                    + "v42 加了「连续 3 帧 > 5200W」的防误触发门槛，结果把真机上真实氮气的\n"
                    + "短峰值也一起滤掉了，表现为完全不动。本版回到单帧进入：\n"
                    + "· 进入：任意一帧 > 5200W\n"
                    + "· 保持：> 5000W 继续消耗\n\n"
                    + "仿真：峰值 1 帧 + 稳态 5100W → 300 帧掉到 0；稳态 5050W 也能掉完；\n"
                    + "稳态 4900W 只掉一格就回充；日常单帧瞬冲 5300W 最多损失一格后回满。"
            )
        case .tftNosV47:
            let asset = FirmwareCatalog.mzMixNosV47
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "按控制器的真实计时模型改的：消耗时长与充能时长是 1 : 3 的固定比例，\n"
                    + "所以仪表只记「什么时候开始用」和「用了多久(d)」，充能总时长就是 3d。\n\n"
                    + "· 松开油门 = 立即停止消耗，当场转入充能（不再走满 15 秒）\n"
                    + "· 用满 15 秒 → 充能 45 秒；用 5 秒 → 只充 15 秒；用 1 秒 → 只充 3 秒\n"
                    + "· 充能中的百分比 = 100 − 2(3d − e)/9，e 是停手后经过的时间，d 被约掉\n"
                    + "· 停止判据 5000W（进入 5300W），日常巡航 5050W 不会误停也不会重触发\n"
                    + "已仿真通过的边界：\n"
                    + "· 满把 15 秒 → 100 单调到 0 → 松手后 45 秒回满\n"
                    + "· 满把 5 秒松手 → 67 起充 → 15 秒回满（比例正确）\n"
                    + "· 满把 1 秒松手 → 93 起充 → 3 秒回满\n"
                    + "· 中途松把 → 立即停，不会继续掉\n"
                    + "· 充能中再满把 → 立刻从 100 重新开始\n"
                    + "· 断电重启 / tick 跨 65535 回绕 / 停放 2 小时 / 0.5Hz 低刷新 → 全部正常\n"
                    + "· 日常 4700W、5050W → 恒 100 不误触发"
            )
        case .tftNosV45:
            let asset = FirmwareCatalog.mzMixNosV45
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "本版修的是存储位置，不是判据，也不是阈值。\n\n"
                    + "根因：v38–v44 一直把进度写在 [0x16]，而那是 nitrogen_boosting 的槽位，\n"
                    + "数据同步层每帧都会按 offset 直接覆盖它。于是算好的进度刚被 UI 读走一格，\n"
                    + "下一帧就被写回原值——这就是「跳 1-2 像素就回弹、开 1 秒回弹 3 秒」。\n"
                    + "这也解释了为什么前四版无论怎么改阈值都没有任何区别。\n\n"
                    + "本版改动：pct → 0x46，phase/魔数 → 0x47，时间戳 → 0x48/0x49。\n"
                    + "这几个 offset 是 boot_animation_mode 等仪表本地配置槽位，控制器不上报，\n"
                    + "整份镜像除信号表本身外没有任何代码读取它们。\n\n"
                    + "行为：\n"
                    + "· 进入：任意一帧 > 5300W\n"
                    + "· 之后按 RTOS tick 推进，每 5 tick 扣 4%，约 13–15 秒走满整条\n"
                    + "· 到 0 后转回充，每 5 tick +1%，约 50 秒回满\n"
                    + "· 回充途中若再次 > 5300W 立即重新进入\n\n"
                    + "仿真（3Hz 刷新 + 每帧覆盖 [0x16] 的真机条件）：\n"
                    + "100→99→95→...→3→0 单调下降，无回弹；对照 v44 同条件为 100,99,100,96,100,96 循环。\n"
                    + "日常 4700W 恒定 → 全程 100，不误触发。"
            )
        case .tftNosV44:
            let asset = FirmwareCatalog.mzMixNosV44
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "改动本质：判据从「逐帧看功率」换成「触发一次就跑完」。\n\n"
                    + "· 进入：任意一帧 > 5300W（氮气起手那一下，日常 4.7kW 峰值到不了）\n"
                    + "· 之后：无条件按 RTOS tick 走完，每 5 个 tick 扣 4%，约 15 秒掉到 0\n"
                    + "· 掉到 0 后转回充，每 5 个 tick 回 1%，约 50 秒回满\n\n"
                    + "这样大电流引起的电压 sag（功率掉到 5000 以下）不会再打断消耗，\n"
                    + "也不会再出现「跳一格就回弹」的来回抖动。\n\n"
                    + "仿真：0.4Hz 与 10Hz 刷新都 15 秒整掉完；日常 4700W 恒定 100% 不动。"
            )
        case .tftNosV39:
            let asset = FirmwareCatalog.mzMixNosV39Probe
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "只验证「跳跃执行流」本身是否被固件接受：106 个信号返回值与原厂逐一对照零差异。\n"
                    + "刷完界面与 v17 完全一致、不会出现氮气栏 —— 这是预期行为，不是没刷进去。"
            )
        case .mz3TftEgg:
            let asset = FirmwareCatalog.mz3TftEgg
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\nMZ3 30 的 TFT 彩蛋固件（上游 2.8.2）。"
            )
        case .lightingV5:
            let asset = FirmwareCatalog.lightingV5
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "v14 灯效底座 + 显示 25 km/h 永久解锁（默认解锁，App 可关，断电重启自动恢复解锁）\n"
                    + "功率爆闪改为固定 5700W 基准（阈值 90% ≈ 5130W，断电后不再需要开氮气标定）\n"
                    + "默认色：F5 爆闪紫 #992ABD、P 档呼吸黄 #FEFA41；默认阈值 90% 且默认开启\n\n"
                    + "刷完先读一次爆闪页再改参数（或点一次恢复默认），否则会被 App 本地默认值覆盖。\n"
                    + "注：本包 App 侧预设已同步为 90% + 开启 + 紫 #992ABD，与固件默认一致。"
            )
        case .lightingFirmware:
            let asset = FirmwareCatalog.lightingFirmware
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n仅适用于 MZMIX2024 的 DIS v601。写入后 DIS 才支持 F2/F3 的灯光设置命令。"
            )
        case .nzmixBoost:
            let asset = FirmwareCatalog.nzmixBoost
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n第三方用户上传固件。仅适用于 NZMIX，写入前请确认车型。"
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
        case .mz3SpeedToggleFirmware:
            return try FirmwareCatalog.load(FirmwareCatalog.mz3SpeedToggle)
        case .tftPowerPanel:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixPowerPanelV17)
        case .tftNosV38:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV38)
        case .tftNosV39:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV39Probe)
        case .tftNosV42:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV42)
        case .tftNosV43:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV43)
        case .tftNosV44:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV44)
        case .tftNosV47:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV47)
        case .tftNosV45:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV45)
        case .mz3TftEgg:
            return try FirmwareCatalog.load(FirmwareCatalog.mz3TftEgg)
        case .lightingV5:
            return try FirmwareCatalog.load(FirmwareCatalog.lightingV5)
        case .lightingFirmware:
            return try FirmwareCatalog.load(FirmwareCatalog.lightingFirmware)
        case .nzmixBoost:
            return try FirmwareCatalog.load(FirmwareCatalog.nzmixBoost)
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

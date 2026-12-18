import Foundation
import SwiftUI
import CoreBluetooth

extension AppModel {
    // MARK: - 固件

    func persistAppearance() {
        UserDefaults.standard.set(appearance.rawValue, forKey: "ninebot.appearance")
    }

    /// 切换车型方案（样式层调用）：写偏好 + 重新校验内置固件
    func setProfile(_ newProfile: FirmwareProfile) {
        guard newProfile != profile else { return }
        profile = newProfile
        persistProfile()
        verifyProfile()
    }

    func persistProfile() {
        UserDefaults.standard.set(profile.rawValue, forKey: "ninebot.profile")
    }

    static var buildTag: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// 校验当前方案的固件；同一构建号 + 同一方案的结果会缓存，避免每次启动/切方案都重算一遍
    func verifyProfile(force: Bool = false) {
        let assets = [
            FirmwareCatalog.stock(for: profile),
            FirmwareCatalog.speed(for: profile),
            FirmwareCatalog.rescue(for: profile),
            FirmwareCatalog.tft(for: profile),
        ].compactMap { $0 }

        let cacheKey = "ninebot.verify.\(Self.buildTag).\(profile.rawValue)"
        if !force,
           let data = UserDefaults.standard.data(forKey: cacheKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data),
           assets.allSatisfy({ saved[$0.fileName] == "OK" }) {
            checks = saved
            return
        }

        checks = [:]
        for asset in assets { checks[asset.fileName] = "校验中…" }
        let key = cacheKey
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
            if results.values.allSatisfy({ $0 == "OK" }),
               let data = try? JSONEncoder().encode(results) {
                UserDefaults.standard.set(data, forKey: key)
            }
            await MainActor.run { self.checks = results }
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
        // 魔改固件（v5）多一道参数核对：车型/电压/电流对不上就别刷这条，退回去选 v14 原厂灯效固件
        if case .lightingV5 = kind {
            confirm = ConfirmState(
                title: "先核对参数：这条是魔改固件",
                message: """
                内置的【灯效解锁 v5】是在上游灯效固件 v14（DIS_v601_v4_Lighting_BLE_v14_Settings，SHA d62ea687…）基础上魔改的，按下面这台车实测标定，请逐项对一遍：

                · 车型：九号 MzMix 2024（MZMIX2024 仪表）
                · 电压平台：76 V
                · 氮气模式电流：约 75 A（5.6–5.7 kW）
                · 普通满把电流：约 60 A（约 4.56 kW）

                只要有一项不一样，请点「取消」，改选「灯效固件 v14」那条原厂固件，不要刷这个魔改版。
                参数不匹配刷进去，爆闪阈值会不对：电更小就一直闪不起来，电更大就一直闪。
                """,
                confirmLabel: "参数一致，继续",
                destructive: true,
                onConfirm: { [weak self] in
                    guard let self else { return }
                    self.confirm = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        self.requestWriteStandardConfirm(kind)
                    }
                }
            )
            return
        }
        requestWriteStandardConfirm(kind)
    }

    /// 常规两步确认（第一次说明 + 第二次车型/电量确认）
    private func requestWriteStandardConfirm(_ kind: WriteKind) {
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

    func executeWrite(_ kind: WriteKind) {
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
                if displayCapEnabled == nil, authenticated {
                    displayCapEnabled = try? await client.readDisplayCap()
                }

                let firmware = try kind.loadData(profile: profile,
                                                 customDIS: customDIS,
                                                 customTFT: customTFT)
                // 板型自检：TFT 板只认明文镜像（RAW4TFT）。误把 DIS 的 TEA 加密整包喂进来时，
                // 设备会一路 ACK 到最后一包，再在 IAP CRC 阶段以 status=8 拒收 —— 白刷一次、还进升级失败页。
                if kind.isTFT, firmware.count < 7 || firmware.prefix(7) != Data("RAW4TFT".utf8) {
                    throw BLEError.message(
                        "这不是 TFT 固件：文件开头不是 RAW4TFT，而是 \(firmware.prefix(4).map { String(format: "%02X", $0) }.joined())。\n\nTFT 板只接受明文镜像（.fw 原文），加密整包是 DIS 侧的东西，写进 TFT 一定在 CRC 阶段被拒。"
                    )
                }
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
                if kind.isTFT {
                    try await client.writeTFT(firmware: firmware, onStage: onStage, onProgress: onProgress)
                } else {
                    try await client.writeDIS(firmware: firmware, onStage: onStage, onProgress: onProgress)
                }
                progress = 1
                stage = "写入完成"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                status = "固件写入完成"
                appendLog("===== 写入完成 =====")
                // F7 只存在仪表 RAM，刷写重启后会自动回到「已关闭」；
                // 实测刷完 v14 后速度又会卡在 25，所以无论刷之前是什么状态，
                // 刷完重连后都主动补发一次 F7 开启（不支持 F7 的固件会静默失败）。
                // 只有刷写前用户自己开着 F7 才恢复；不主动替用户解除 25 km/h 上限
                if displayCapEnabled == true {
                    pendingDisplayCapRestore = true
                    displayCapEnabled = nil
                    appendLog("[F7] 刷写前显示修复为开启，重连后自动恢复")
                } else {
                    displayCapEnabled = nil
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

    func updateOTAETA(packetIndex: Int, packetCount: Int, percent: Int) {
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

    static func formatDuration(milliseconds: Double) -> String {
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

}

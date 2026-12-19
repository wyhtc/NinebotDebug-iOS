import Foundation
import SwiftUI
import CoreBluetooth

extension AppModel {
    // MARK: - 固件

    func persistAppearance() {
        UserDefaults.standard.set(appearance.rawValue, forKey: "ninebot.appearance")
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
        otaActive = true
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
                otaActive = false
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
                case .tftStock, .customTFT, .tftPowerPanel, .tftMenuV17Legacy, .tftNosV55, .tftNosV57:
                    try await client.writeTFT(firmware: firmware, onStage: onStage, onProgress: onProgress)
                default:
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

    private var selfTestCacheKey: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        return "selftest.passed." + v
    }

    func runSelfTest(force: Bool = false) {
        // 同一构建的协议自检结果（TEA 往返 + Encryption2）是确定的，缓存下来，重启不再重算
        let key = selfTestCacheKey
        if !force, let cached = UserDefaults.standard.array(forKey: key) as? [String], !cached.isEmpty {
            selfTestLines = cached
            selfTestOK = true
            return
        }
        selfTestLines = ["正在运行…"]
        selfTestOK = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ProtocolSelfTest.run()
            }.value
            selfTestLines = result.lines
            selfTestOK = result.passed
            if result.passed { UserDefaults.standard.set(result.lines, forKey: key) }
            appendLog("[SELFTEST] \(result.passed ? "PASS" : "FAIL") · " + result.lines.joined(separator: " | "))
        }
    }

}

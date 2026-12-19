import Foundation
import SwiftUI
import CoreBluetooth

extension AppModel {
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
            self.appendLog(ok ? "[EBS] 灯效协议可用（v14 TFT R4）" : "[EBS] 未检测到 DIS 菜单配套固件 v14")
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
    /// 刷写前 F7 是开启状态时记下，仪表重启并重新认证后自动重新开启
    /// 刷写后是否自动解除 25 km/h 上限（默认开；可在「关于」关闭）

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

    func rebuildPowerPeak(_ settings: PowerPeak.Settings) {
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

    func channel(_ color: Color, _ index: Int) -> Int {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let value = [r, g, b][max(0, min(2, index))]
        return Int((value * 255).rounded())
    }

    func runExtra(_ title: String, _ action: @escaping () async throws -> Void) {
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

}

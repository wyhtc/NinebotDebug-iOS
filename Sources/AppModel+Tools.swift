import Foundation
import SwiftUI
import CoreBluetooth

extension AppModel {
    // MARK: - 保活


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

    static func parseHex(_ text: String) -> Data? {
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

    static let bfgReadProfile = Data([0x5A, 0xA5, 0x01, 0x3E, 0x10, 0x01, 0x00, 0x02])

    func bfgProfileByte(voltage: Int, ah: Double) -> Int? {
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

    // MARK: - 日志

    static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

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
    case lightingFirmwareMagic
    case lightingFirmwareMagicV5
    case mz3SpeedToggleFirmware
    case mz3TftEgg
    case tftPowerPanel
    case tftMenuV17Legacy
    case tftNosV55
    case tftNosV57
    case tftStock
    case customDIS
    case customTFT

    var logTitle: String {
        switch self {
        case .disStock: return "DIS 原厂"
        case .disSpeed: return "DIS 显示解锁"
        case .disRescue: return "DIS F2Z 救砖"
        case .nzmixBoost: return "NZMIX 加速爆闪"
        case .lightingFirmware: return "DIS 菜单配套固件 v14 TFT R4"
        case .lightingFirmwareMagic: return "魔改灯效 R4 v5"
        case .lightingFirmwareMagicV5: return "魔改灯效 v5（旧组合）"
        case .mz3SpeedToggleFirmware: return "MZ3 可控速度显示固件"
        case .mz3TftEgg: return "MZ3 TFT 彩蛋版"
        case .tftPowerPanel: return "TFT 实用版 v19.4"
        case .tftMenuV17Legacy: return "TFT 功率面板 v17"
        case .tftNosV55: return "TFT 氮气动画 v55"
        case .tftNosV57: return "TFT 氮气槽 v57"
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
            let asset = FirmwareCatalog.mzMixMenuV194
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\nMZ MIX 2024 的 TFT 实用菜单（安卓 2.9.1）。\n"
                    + "⚠️ 必须与「灯效固件 v14 TFT R4」或「魔改 R4」成对刷写。\n"
                    + "只刷一个会导致车辆设置菜单通讯异常；魔改 R4 少了 v19.4，新菜单项也不会出现。"
            )
        case .tftMenuV17Legacy:
            let asset = FirmwareCatalog.mzMixPowerPanelV17
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "配套「魔改 v5」或「灯效 v14 Settings」使用（v17 组合）。\n"
                    + "刷它时 DIS 也要刷成 Settings 基底版本，否则同样是不配套。"
            )
        case .tftNosV55:
            let asset = FirmwareCatalog.tftNosV55
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "测试向固件：v17 功率面板镜像 + NOS 槽动态绘制。\n"
                    + "配套 DIS 用 v14 Settings 基底（魔改 v5），不是 R4 + v19.4。\n"
                    + "⚠️ 仅用于验证氮气显示，日常骑行建议刷回 v17。"
            )
        case .tftNosV57:
            let asset = FirmwareCatalog.tftNosV57
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "测试向固件：status(0x22) 恒返回 2 强制画出氮气槽，percent(0x3B) 直通真实值。\n"
                    + "屏幕上出现的百分比只可能来自模块本身。\n"
                    + "配套 DIS 用 v14 Settings 基底（魔改 v5）；配 R4 + v19.4 会不配套。"
            )
        case .mz3TftEgg:
            let asset = FirmwareCatalog.mz3TftEgg
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\nMZ3 30 的 TFT 彩蛋固件（上游 2.8.2）。"
            )
        case .lightingFirmwareMagicV5:
            let asset = FirmwareCatalog.lightingFirmwareMagicV5
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "自用改版 v5 原始版本：25 解锁 + 功率峰值爆闪默认开（阈值 90%、基准 5700W）+ 紫/黄配色。\n"
                    + "⚠️ 必须与「TFT 功率面板 v17」成对刷写。这套组合已实车跑过；"
                    + "配 v19.4 会菜单通讯异常。"
            )
        case .lightingFirmwareMagic:
            let asset = FirmwareCatalog.lightingFirmwareMagicR4
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "官方 v14 TFT R4 为基底，叠加你灯效 v5 的 53 字节改动（紫色爆闪配色 + 解 25）。\n"
                    + "与官方 R4 的改动零冲突，但菜单项与新代码的联动未实车验证。\n"
                    + "⚠️ 同样必须与「TFT 实用菜单 v19.4」成对刷写。"
            )
        case .lightingFirmware:
            let asset = FirmwareCatalog.lightingFirmware
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n仅适用于 MZMIX2024 的 DIS v601。写入后 DIS 才支持 F2/F3 的灯光设置命令，并启用彩虹灯效与行车灯配色轮换。\n"
                    + "⚠️ 必须与「TFT 实用菜单 v19.4」成对刷写，只刷一个会导致车辆设置菜单通讯异常。"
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
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixMenuV194)
        case .tftMenuV17Legacy:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixPowerPanelV17)
        case .tftNosV55:
            return try FirmwareCatalog.load(FirmwareCatalog.tftNosV55)
        case .tftNosV57:
            return try FirmwareCatalog.load(FirmwareCatalog.tftNosV57)
        case .mz3TftEgg:
            return try FirmwareCatalog.load(FirmwareCatalog.mz3TftEgg)
        case .lightingFirmware:
            return try FirmwareCatalog.load(FirmwareCatalog.lightingFirmware)
        case .lightingFirmwareMagic:
            return try FirmwareCatalog.load(FirmwareCatalog.lightingFirmwareMagicR4)
        case .lightingFirmwareMagicV5:
            return try FirmwareCatalog.load(FirmwareCatalog.lightingFirmwareMagicV5)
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

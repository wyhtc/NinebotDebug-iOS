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
    case lightingV5
    case mz3SpeedToggleFirmware
    case mz3TftEgg
    case tftPowerPanel
    case tftNosProbe
    case tftNosV56B
    case tftStock
    case customDIS
    case customTFT

    /// 目标板型：TFT 走 0x03 板，其余走 DIS。
    /// 这里用穷举 switch（不写 default），新增 case 时编译器会强制表态，
    /// 避免像 v56 那样漏配、被当成 DIS 固件写进去（设备会以 IAP BEGIN status=1 拒绝）。
    var isTFT: Bool {
        switch self {
        case .tftStock, .customTFT, .tftPowerPanel, .tftNosProbe, .tftNosV56B:
            return true
        case .disStock, .disSpeed, .disRescue, .nzmixBoost, .lightingFirmware,
             .lightingV5, .mz3SpeedToggleFirmware, .mz3TftEgg, .customDIS:
            return false
        }
    }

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
        case .tftNosProbe: return "TFT NOS 探针 v53p"
        case .tftNosV56B: return "TFT 氮气槽 v56b"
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
        case .tftNosV56B:
            let asset = FirmwareCatalog.mzMixNosV56B
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "不自算数据：状态位一律报 2（含 0，待机也能看到槽），百分比原样透传。\n"
                    + "屏上数字只能来自模块真值 —— 会掉=真值存在；恒 0=车上没有这条数据。\n"
                    + "只改 TFT（0x03），不动 DIS。"
            )
        case .tftNosProbe:
            let asset = FirmwareCatalog.mzMixNosProbeV53P
            return Description(
                title: asset.label,
                message: "\(asset.fileName)\nsize \(asset.size)\n\n"
                    + "诊断用：每读一次氮气百分比就 +7%，到 100 回 0。\n"
                    + "刷完盯着槽看 10 秒：数字在跳 → 屏幕会周期性读该字段；钉死不动 → 只读过一次。\n"
                    + "只改 TFT（0x03），不动 DIS，可随时用 v56 / v55 / 原厂覆盖回去。"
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
        case .tftNosV56B:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosV56B)
        case .tftNosProbe:
            return try FirmwareCatalog.load(FirmwareCatalog.mzMixNosProbeV53P)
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

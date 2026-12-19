import SwiftUI
import UIKit

extension RootView {
    // MARK: - TFT



    // MARK: - 灯条

    @ViewBuilder var lightsRows: some View {
        Text("灯条与油门爆闪")
            .font(.footnote)
            .foregroundStyle(.secondary)
        DisclosureGroup("灯条", isExpanded: animatedBinding($foldLightBar)) {

        ColorPicker("颜色", selection: $model.lastRGB, supportsOpacity: false)
        Button {
            model.setHandleLight(model.lastRGB)
        } label: {
            Label {
                Text("发送到两侧灯条")
            } icon: {
                IconTile(symbol: "lightbulb.fill")
            }
        }

        HStack(spacing: 18) {
            preset("白", .white)
            preset("红", .red)
            preset("绿", .green)
            preset("蓝", .blue)
            preset("关", .black)
            Spacer()
        }
        .padding(.vertical, 2)

        DisclosureGroup("高级", isExpanded: animatedBinding($foldAdvanced)) {
            Toggle("第 4 字节固定 255", isOn: $model.rgbForceWhiteChannel)
            Toggle("使用无应答写", isOn: Binding(
                get: { !model.rgbUseResponseWrite },
                set: { model.rgbUseResponseWrite = !$0 }
            ))
        }
            }
            DisclosureGroup("油门爆闪", isExpanded: animatedBinding($foldThrottle)) {
        Button {
            model.readThrottle()
        } label: {
            Label {
                Text(model.throttleLoaded ? "重新读取设置" : "读取当前设置")
            } icon: {
                IconTile(symbol: "arrow.down.circle")
            }
        }
        .disabled(model.throttleBusy)

        Toggle("启用油门爆闪", isOn: $model.throttle.enabled)
            .disabled(!model.authenticated)
        HStack {
            Text("阈值")
            Slider(value: Binding(
                get: { Double(model.throttle.thresholdPercent) },
                set: { model.throttle.thresholdPercent = Int($0.rounded()) }
            ), in: 0...100, step: 1)
            Text("\(model.throttle.thresholdPercent)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        ColorPicker("颜色", selection: Binding(
            get: { model.throttle.color },
            set: { model.setThrottleColor($0) }
        ), supportsOpacity: false)
        Picker("输入来源", selection: $model.throttle.source) {
            Text("A · mcu_handle").tag(0)
            Text("B · handle_ad").tag(1)
            Text("C · vcu_can").tag(2)
        }

        Button {
            model.readThrottleInputs()
        } label: {
            Label {
                Text("读取油门输入")
            } icon: {
                IconTile(symbol: "waveform.path.ecg")
            }
        }
        .disabled(model.throttleBusy)

        if let inputs = model.throttleInputs {
            Text("A \(inputs.valid(for: 0) ? "\(inputs.mcuHandle)" : "—")   B \(inputs.valid(for: 1) ? "\(inputs.localHandleAD)" : "—")   C \(inputs.valid(for: 2) ? "\(inputs.vcuCanHandleAD)" : "—")   5V \(inputs.vcu5vAD)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }

        HStack(spacing: 14) {
            Button("记录松开点") { model.calibrateThrottle(false) }
                .disabled(model.throttleInputs == nil)
            Button("记录全油门") { model.calibrateThrottle(true) }
                .disabled(model.throttleInputs == nil)
        }
        .buttonStyle(.borderless)

        Button {
            model.writeThrottle()
        } label: {
            Label {
                Text("写入设置")
            } icon: {
                IconTile(symbol: "arrow.up.circle")
            }
        }
        .disabled(model.throttleBusy || !model.throttle.calibrated)

        Button("恢复默认") { model.resetThrottle() }
            .disabled(model.throttleBusy)
            }
        Text("连接并认证后才能读取或写入。灯条命令即时生效；油门爆闪需要先刷 DIS 菜单配套固件 v14 TFT R4。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    func preset(_ name: String, _ color: Color) -> some View {
        Button {
            model.lastRGB = color
            model.setHandleLight(color)
        } label: {
            VStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 26, height: 26)
                    .overlay(Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                Text(name).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }


    @ViewBuilder var extraRows: some View {
        Text("灯效与诊断")
            .font(.footnote)
            .foregroundStyle(.secondary)
        DisclosureGroup("灯效（P 档 / 行车灯）", isExpanded: animatedBinding($foldLighting)) {
                Text("呼吸模式在「P 档灯」的模式里选，不需要单独的呼吸灯命令。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                zoneEditor(zone: 0, title: "P 档灯")
                zoneEditor(zone: 1, title: "行车灯")
                HStack(spacing: 18) {
                    Button("读取") { model.readLighting() }
                    Button("写入") { model.writeLighting() }
                    Button("默认") { model.resetLighting() }
                    Spacer()
                }
                .buttonStyle(.borderless)
            }

            DisclosureGroup("仪表显示修复（F7）", isExpanded: animatedBinding($foldF7)) {
                LabeledRow("状态") {
                    Text(model.displayCapEnabled.map { $0 ? "已开启（不限 25 km/h）" : "已关闭" } ?? "未读取")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    Button("读取") { model.readDisplayCap() }
                    Button("开启") { model.setDisplayCap(true) }
                    Button("关闭") { model.setDisplayCap(false) }
                    Spacer()
                }
                .buttonStyle(.borderless)
                .disabled(!model.authenticated)
                Text("仅改内存，仪表重启后恢复关闭。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup("功率诊断", isExpanded: animatedBinding($foldPowerDiag)) {
                Button("读取功率快照") { model.readPowerDiagnostic() }
                if let sample = model.powerSample {
                    Text("归一化 \(sample.hasNormalized ? "\(sample.normalized)" : "无效") · 原始 \(sample.hasRaw ? "\(sample.raw)" : "无效") · 除数 \(sample.hasDivisor ? "\(sample.divisor)" : "无效")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup("功率峰值灯", isExpanded: animatedBinding($foldPowerPeak)) {
                Toggle("启用", isOn: Binding(
                    get: { model.powerPeakSettings.enabled },
                    set: { model.setPowerPeakEnabled($0) }
                ))
                HStack {
                    Text("阈值")
                    Slider(value: Binding(
                        get: { Double(model.powerPeakSettings.thresholdPercent) },
                        set: { model.setPowerPeakThreshold(Int($0.rounded())) }
                    ), in: 0...100, step: 1)
                    Text("\(model.powerPeakSettings.thresholdPercent)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
                Picker("灯效", selection: Binding(
                    get: { model.powerPeakSettings.mode },
                    set: { model.setPowerPeakMode($0) }
                )) {
                    ForEach(0...4, id: \.self) { m in
                        Text(LightingProtocol.modeName(m)).tag(m)
                    }
                }
                if LightingProtocol.supportsColor(model.powerPeakSettings.mode) {
                    ColorPicker("主色", selection: Binding(
                        get: { model.powerPeakSettings.color },
                        set: { model.setPowerPeakColor($0) }
                    ), supportsOpacity: false)
                }
                if LightingProtocol.supportsSecondColor(model.powerPeakSettings.mode) {
                    ColorPicker("第二色", selection: Binding(
                        get: { model.powerPeakSettings.secondColor },
                        set: { model.setPowerPeakSecondColor($0) }
                    ), supportsOpacity: false)
                }
                if LightingProtocol.supportsStrobeHz(model.powerPeakSettings.mode) {
                    HStack {
                        Text("频率").font(.caption2)
                        Slider(value: Binding(
                            get: { Double(model.powerPeakSettings.strobeHz) },
                            set: { model.setPowerPeakStrobeHz(Int($0.rounded())) }
                        ), in: 1...10, step: 1)
                        Text("\(model.powerPeakSettings.strobeHz) Hz")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                HStack(spacing: 18) {
                    Button("读取") { model.readPowerPeak() }
                    Button("写入") { model.writePowerPeak() }
                    Button("清峰值") { model.clearPowerPeak() }
                    Spacer()
                }
                .buttonStyle(.borderless)
                if let peak = model.powerPeak {
                    Text("原始 \(peak.hasRaw ? "\(peak.raw)" : "—") · 峰值 \(peak.hasPeak ? "\(peak.peak)" : "—") · \(peak.hasPercent ? "\(peak.percent)%" : "—")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if peak.hasPercent {
                        let th = model.powerPeakSettings.thresholdPercent
                        let short = peak.percent < th
                        Text(short
                             ? "当前 \(peak.percent)% 低于阈值 \(th)%：峰值可能偏高（比如满电时学到的），建议点「清峰值」后在当前电量下重新拧一次全油门。"
                             : "当前 \(peak.percent)% · 阈值 \(th)% · 超过阈值就会触发。")
                            .font(.caption2)
                            .foregroundStyle(short ? .orange : .secondary)
                    }
                }
            }
        Text("这些命令需要 DIS v601 灯效固件，未刷时车端不会应答。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    func zoneEditor(zone: Int, title: String) -> some View {
        let state = model.lighting.state(zone)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { state.mode },
                    set: { model.setLightingMode(zone: zone, mode: $0) }
                )) {
                    ForEach(0...4, id: \.self) { mode in
                        Text(LightingProtocol.modeName(mode)).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            if LightingProtocol.supportsColor(state.mode) {
                ColorPicker("主色", selection: Binding(
                    get: { state.color },
                    set: { model.setLightingColor(zone: zone, color: $0) }
                ), supportsOpacity: false)
            } else {
                Text("彩虹模式不需要选色").font(.caption2).foregroundStyle(.secondary)
            }

            if LightingProtocol.supportsSecondColor(state.mode) {
                ColorPicker("第二色", selection: Binding(
                    get: { state.secondColor },
                    set: { model.setLightingSecondColor(zone: zone, color: $0) }
                ), supportsOpacity: false)
            }

            if LightingProtocol.supportsStrobeHz(state.mode) {
                HStack {
                    Text("频率").font(.caption2)
                    Slider(value: Binding(
                        get: { Double(state.strobeHz) },
                        set: { model.setLightingStrobeHz(zone: zone, hz: Int($0.rounded())) }
                    ), in: 1...10, step: 1)
                    Text("\(state.strobeHz) Hz")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder var mz3Rows: some View {
        Text("MZ3 速度显示 · 0xFE")
            .font(.footnote)
            .foregroundStyle(.secondary)
            Button {
                model.readMz3Speed()
            } label: {
                Label {
                    HStack {
                        Text("读取速度显示状态")
                        Spacer()
                        if let toggle = model.mz3Toggle {
                            Text(toggle.unlocked ? "已解锁" : "已锁定")
                                .foregroundStyle(toggle.unlocked ? .green : .secondary)
                        }
                    }
                } icon: {
                    IconTile(symbol: "speedometer")
                }
            }
            .disabled(model.extraBusy)

            Button {
                model.setMz3Speed(!(model.mz3Toggle?.unlocked ?? false))
            } label: {
                Label {
                    Text(model.mz3Toggle?.unlocked == true ? "切换为锁定" : "切换为解锁")
                } icon: {
                    IconTile(symbol: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(model.extraBusy)

            Button {
                model.requestWrite(.mz3SpeedToggleFirmware)
            } label: {
                writeLabel("写入可控速度显示固件",
                           FirmwareCatalog.mz3SpeedToggle.fileName,
                           symbol: "arrow.down.doc")
            }
            .disabled(!canWrite)

            Button {
                model.requestWrite(.mz3TftEgg)
            } label: {
                writeLabel("写入 TFT 彩蛋版 v607",
                           FirmwareCatalog.mz3TftEgg.fileName,
                           symbol: "sparkles")
            }
            .disabled(!canWrite)
        Text("先刷「可控速度显示固件」，再用开关切换。切换后回读校验，参数不一致会提示。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder var batteryRows: some View {
        Text("电池容量")
            .font(.footnote)
            .foregroundStyle(.secondary)
        if let profile = model.batteryProfile {
                LabeledRow("当前") {
                    Text("\(model.batteryVoltage)V · \(String(format: "%.1f", Double(BfgProfileCatalog.expectedCore(profile)) / 1000))Ah (0x\(String(format: "%02X", profile)))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("尚未读取")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("电压", selection: $model.batteryVoltage) {
                Text("72V").tag(72)
                Text("60V").tag(60)
                Text("48V").tag(48)
            }

            Picker("容量档", selection: $model.batteryCapacityAh) {
                ForEach(BfgProfileCatalog.capacities(forVoltage: model.batteryVoltage), id: \.self) { ah in
                    Text(String(format: "%.1f Ah · %.0f mAh", ah, ah * 1000)).tag(ah)
                }
            }

            HStack(spacing: 16) {
                Button("读取") { model.readBatteryCapacity() }
                Button("恢复") { model.restoreBatteryCapacity() }
                Spacer()
                Button("写入") { model.confirmBatteryWrite() }
                    .font(.body.weight(.semibold))
            }
            .disabled(!model.authenticated || model.batteryBusy)
        Text(model.authenticated
             ? "改写计量模块的容量档与电压档。写错会让电量、续航与充电指示失真，写入前会自动保存读取值用于「恢复」。"
             : "连接并认证后可读取或写入。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    func lightingStatusText(_ model: AppModel) -> String {
        switch model.lightingFirmwareReady {
        case .some(true): return "当前 DIS：v14 TFT R4 已就绪"
        case .some(false): return "当前 DIS：未检测到 v14 TFT R4，刷完才有灯光设置"
        case .none: return "DIS v601 专用，刷完才有灯光设置"
        }
    }

    @ViewBuilder var debugRows: some View {
        DisclosureGroup {
                HStack {
                    Text("帧（hex）").font(.caption)
                    TextField("5AA5013E10010002", text: $model.debugHex)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }
                Button("发送") { model.sendDebugFrame() }
                    .disabled(!model.authenticated || model.debugBusy)

                HStack {
                    Text("读寄存器").font(.caption)
                    Picker("模块", selection: $model.debugModule) {
                        Text("0x01 仪表").tag(0x01)
                        Text("0x10 计量").tag(0x10)
                        Text("0x04 车机").tag(0x04)
                    }
                    .labelsHidden()
                    TextField("00", text: $model.debugIndex)
                        .font(.caption.monospaced())
                        .frame(width: 46)
                }
                Button("读取该寄存器") { model.readDebugRegister() }
                    .disabled(!model.authenticated || model.debugBusy)

                if !model.debugReply.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最近回应").font(.caption).foregroundStyle(.secondary)
                        Text(model.debugReply)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }
        } label: {
            Text("调试台")
        }
        Text("手动发帧用于排查：回应必须是同一命令 +3（读 0x01 → 回 0x04，写 0x02 → 回 0x05）。写错寄存器可能让仪表异常，慎用。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

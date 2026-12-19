import SwiftUI

// MARK: - 灯光编辑（F1 v4：模式 / 主色 / 第二色 / 频率）

struct UpLightingZoneEditor: View {
    @ObservedObject var model: AppModel
    let zone: Int

    private var state: LightingProtocol.State { model.lighting.state(zone) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(LightingProtocol.zoneName(zone))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Up.text)
                Spacer()
                Menu {
                    ForEach(0...4, id: \.self) { mode in
                        Button(LightingProtocol.modeName(mode)) {
                            model.setLightingMode(zone: zone, mode: mode)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(LightingProtocol.modeName(state.mode))
                            .font(.system(size: 13))
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Up.accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Up.accentSoft))
                }
            }

            if LightingProtocol.supportsColor(state.mode) {
                ColorPicker("主色", selection: Binding(
                    get: { state.color },
                    set: { model.setLightingColor(zone: zone, color: $0) }
                ), supportsOpacity: false)
                    .font(.system(size: 13))
                    .foregroundStyle(Up.muted)
            }
            if LightingProtocol.supportsSecondColor(state.mode) {
                ColorPicker("第二色", selection: Binding(
                    get: { state.secondColor },
                    set: { model.setLightingSecondColor(zone: zone, color: $0) }
                ), supportsOpacity: false)
                    .font(.system(size: 13))
                    .foregroundStyle(Up.muted)
            }
            if LightingProtocol.supportsStrobeHz(state.mode) {
                HStack(spacing: 8) {
                    Text("频率").font(.system(size: 13)).foregroundStyle(Up.muted)
                    Slider(value: Binding(
                        get: { Double(state.strobeHz) },
                        set: { model.setLightingStrobeHz(zone: zone, hz: Int($0.rounded())) }
                    ), in: 1...10, step: 1)
                    .tint(Up.accent)
                    Text("\(state.strobeHz) Hz")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Up.muted)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - 灯效与诊断面板内容

struct UpDiagnosticsContent: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // —— F7 显示修复
            Text("仪表显示修复（F7）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Up.muted)
                .padding(.bottom, 8)
            HStack(spacing: 10) {
                Text(model.displayCapEnabled.map { $0 ? "已开启 · 无 25 km/h 上限" : "已关闭" } ?? "未读取")
                    .font(.system(size: 13))
                    .foregroundStyle(Up.muted)
                Spacer()
                UpSmallButton(title: "读取") { model.readDisplayCap() }
                UpSmallButton(title: "开启") { model.setDisplayCap(true) }
                UpSmallButton(title: "关闭") { model.setDisplayCap(false) }
            }
            Text("刷了带解锁的灯效固件：重启仪表自动恢复开启，点「关闭」只在本次上电有效。\n原厂固件：仅改内存，重启后恢复关闭。")
                .font(.system(size: 11))
                .foregroundStyle(Up.muted)
                .padding(.top, 4)

            Divider().padding(.vertical, 12)

            // —— 功率峰值灯（F5 v3）
            Text("功率峰值灯（F5）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Up.muted)
                .padding(.bottom, 8)
            if let snap = model.powerPeak {
                HStack(spacing: 6) {
                    Text("原始 \(snap.raw) · 峰值 \(snap.peak) · \(snap.percent)%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Up.muted)
                    Spacer()
                }
                .padding(.bottom, 6)
            }
            Toggle(isOn: Binding(
                get: { model.powerPeakSettings.enabled },
                set: { model.setPowerPeakEnabled($0) }
            )) {
                Text("启用").font(.system(size: 14)).foregroundStyle(Up.text)
            }
            .tint(Up.accent)

            HStack(spacing: 8) {
                Text("阈值").font(.system(size: 13)).foregroundStyle(Up.muted)
                Slider(value: Binding(
                    get: { Double(model.powerPeakSettings.thresholdPercent) },
                    set: { model.setPowerPeakThreshold(Int($0.rounded())) }
                ), in: 0...100, step: 5)
                .tint(Up.accent)
                Text("\(model.powerPeakSettings.thresholdPercent)%")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Up.muted)
                    .frame(width: 44, alignment: .trailing)
            }

            if LightingProtocol.supportsColor(model.powerPeakSettings.mode) {
                ColorPicker("主色", selection: Binding(
                    get: { model.powerPeakSettings.color },
                    set: { model.setPowerPeakColor($0) }
                ), supportsOpacity: false)
                    .font(.system(size: 13))
                    .foregroundStyle(Up.muted)
            }
            if LightingProtocol.supportsSecondColor(model.powerPeakSettings.mode) {
                ColorPicker("第二色", selection: Binding(
                    get: { model.powerPeakSettings.secondColor },
                    set: { model.setPowerPeakSecondColor($0) }
                ), supportsOpacity: false)
                    .font(.system(size: 13))
                    .foregroundStyle(Up.muted)
            }

            HStack(spacing: 10) {
                UpSmallButton(title: "读取") { model.readPowerPeak() }
                UpSmallButton(title: "写入") { model.writePowerPeak() }
                UpSmallButton(title: "清峰值") { model.clearPowerPeak() }
            }
            .padding(.top, 8)

            Divider().padding(.vertical, 12)

            // —— 油门爆闪（F2 / F3）
            Text("油门爆闪（F2 / F3）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Up.muted)
                .padding(.bottom, 8)
            if let inputs = model.throttleInputs {
                Text("原始值 A=\(inputs.mcuHandle) B=\(inputs.localHandleAD) C=\(inputs.vcuCanHandleAD)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Up.muted)
                    .padding(.bottom, 6)
            }
            HStack(spacing: 10) {
                UpSmallButton(title: "读取设置") { model.readThrottle() }
                UpSmallButton(title: "读取油门") { model.readThrottleInputs() }
                UpSmallButton(title: "重置") { model.resetThrottle() }
            }
            Text("油门设置需要先刷「灯效固件 v14」（TFT R4 组合或魔改 R4）。松开点与全油门点必须不同才能启用；写入后请断电重启仪表。")
                .font(.system(size: 11))
                .foregroundStyle(Up.muted)
                .padding(.top, 6)

            Divider().padding(.vertical, 12)

            // —— 功率诊断（F4）
            Text("功率诊断（F4）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Up.muted)
                .padding(.bottom, 8)
            if let s = model.powerSample {
                Text("归一化 \(s.hasNormalized ? "\(s.normalized)" : "—") · 原始 \(s.hasRaw ? "\(s.raw)" : "—") · 除数 \(s.hasDivisor ? "\(s.divisor)" : "—")")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Up.muted)
                    .padding(.bottom, 6)
            }
            UpSmallButton(title: "读取一次") { model.readPowerDiagnostic() }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Up.surface))
    }
}

struct UpSmallButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Up.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Up.surfaceAlt))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 外观与密钥

struct UpAppearancePicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Picker("外观", selection: Binding<AppearanceMode>(
            get: { model.appearance },
            set: { mode in
                model.appearance = mode
                model.persistAppearance()
            }
        )) {
            Text("浅色").tag(AppearanceMode.light)
            Text("深色").tag(AppearanceMode.dark)
            Text("系统").tag(AppearanceMode.system)
        }
        .pickerStyle(.segmented)
    }
}

struct UpSavedKeysList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.savedKeys.isEmpty {
                Text("本机没有保存的密钥")
                    .font(.system(size: 13))
                    .foregroundStyle(Up.muted)
            } else {
                ForEach(model.savedKeys) { key in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key.name.isEmpty ? key.serial : key.name)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Up.text)
                            Text(key.serial)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Up.muted)
                        }
                        Spacer()
                        Button("删除") { model.deleteSavedKey(key) }
                            .font(.system(size: 12))
                            .foregroundStyle(Up.accent)
                            .buttonStyle(.plain)
                    }
                    if key.id != model.savedKeys.last?.id { Divider() }
                }
                Button("清空全部") { model.deleteAllSavedKeys() }
                    .font(.system(size: 12))
                    .foregroundStyle(Up.accent)
                    .buttonStyle(.plain)
                    .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Up.surface))
    }
}

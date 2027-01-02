import SwiftUI

struct TuningTabView: View {
    @ObservedObject var model: AppModel
    let readingFirmware: FirmwareImportTarget?
    @Binding var showLightBar: Bool
    @Binding var showThrottle: Bool
    @Binding var showPowerDiagnostic: Bool
    @Binding var showPowerPeak: Bool
    let onGoToConnect: () -> Void

    private var canUseVehicleControls: Bool {
        model.connected && model.authenticated && model.isOperationIdle
    }

    private func canWrite(_ kind: WriteKind, entry: FirmwareEntry) -> Bool {
        readingFirmware == nil && model.canManageFirmware && model.canUseMz3Display &&
            model.writeRestriction(kind, entry: entry) == nil
    }

    var body: some View {
        CompatNavigationHiddenStack {
            UpForm {
                UpSection {
                    VehicleSafetyBannerCard(model: model, onGoToConnect: onGoToConnect)
                } header: {
                    Text("车型认证与防误刷核对")
                } footer: {
                    if model.profile != .mzmix2024 && model.profile != .f2z110max && model.profile != .mz3_30 {
                        Text("当前车型（\(model.profile.rawValue)）无专用灯效项，下方提供通用电池配置与调试台。")
                    }
                }

                if model.profile == .f2z110max {
                    UpSection {
                        NavigationLink {
                            UpPushedPage(title: "F2Z 灯效固件") { F2ZLightingView(model: model) }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("制作 DIS 2401 灯效包")
                                    Text("低 P 档灯与行车灯 · 仅限 0KDK 半彩屏")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                IconTile(symbol: "lightbulb.fill", tint: .orange)
                            }
                        }
                        .disabled(!model.canPrepareF2ZLighting || readingFirmware != nil)
                    } header: {
                        Text("F2z 灯光定制")
                    }
                }

                if model.profile == .mzmix2024 {
                    UpSection {
                        lightSection.disabled(!model.canUseMzMixControls)
                        throttleLightSection.disabled(!model.canUseMzMixControls)
                        extraLightingSection.disabled(!model.canUseMzMixControls)
                        NavigationLink {
                            UpPushedPage(title: "TFT 首页背景") { TFTWallpaperView(model: model, link: nil) }
                        } label: {
                            Label("TFT 首页背景", systemImage: "photo")
                        }
                        .disabled(!model.canUseMzMixControls || !model.isOperationIdle)
                    } header: {
                        Text("MZMIX 灯光与表显")
                    } footer: {
                        Text(model.canUseMzMixControls
                             ? "灯效与诊断需要 DIS v601 灯效固件。"
                             : "请连接并认证 MZMIX2024（0WDA）后再操作。")
                    }

                    UpSection {
                        powerDiagnosticGroup.disabled(!model.canUseMzMixControls)
                        powerPeakGroup.disabled(!model.canUseMzMixControls)
                    } header: {
                        Text("功率监测")
                    }
                }

                if model.profile == .mz3_30 {
                    UpSection {
                        mz3UpSection
                    } header: {
                        Text("MZ3 表显")
                    }
                }

                UpSection {
                    BatteryProfileSection(model: model)
                } header: {
                    Text("电池配置")
                }

                UpSection {
                    DiagnosticConsoleSection(model: model)
                        .id(model.vehicleSession)
                } header: {
                    Text("车机诊断")
                }
            }
            .disabled(model.writingFirmware || model.preparingTFT)
        }
    }

    // MARK: - 灯条

    private var lightSection: some View {
        DisclosureGroup("两侧灯条", isExpanded: $showLightBar.animation()) {
            ColorPicker("颜色", selection: $model.lastRGB, supportsOpacity: false)
            Button {
                model.setHandleLight(model.lastRGB)
            } label: {
                Label {
                    Text("发送到两侧灯条")
                } icon: {
                    IconTile(symbol: "lightbulb.fill", tint: .orange)
                }
            }
            .disabled(!canUseVehicleControls)

            HStack(spacing: 18) {
                preset("白", .white)
                preset("红", .red)
                preset("绿", .green)
                preset("蓝", .blue)
                preset("关", .black)
                Spacer()
            }
            .padding(.vertical, 2)

            DisclosureGroup("高级") {
                Toggle("第 4 字节固定 255", isOn: $model.rgbForceWhiteChannel)
                Toggle("使用无应答写", isOn: Binding(
                    get: { !model.rgbUseResponseWrite },
                    set: { model.rgbUseResponseWrite = !$0 }
                ))
            }
            Text("命令即时生效，需要车机固件支持自定义灯色。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func preset(_ name: String, _ color: Color) -> some View {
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
        .disabled(!canUseVehicleControls)
    }

    // MARK: - 油门爆闪

    private var throttleLightSection: some View {
        DisclosureGroup("油门爆闪", isExpanded: $showThrottle.animation()) {
            Button {
                model.readThrottle()
            } label: {
                Label {
                    Text(model.throttleLoaded ? "重新读取设置" : "读取当前设置")
                } icon: {
                    IconTile(symbol: "arrow.down.circle")
                }
            }
            .disabled(!canUseVehicleControls)

            Toggle("启用油门爆闪", isOn: $model.throttle.enabled)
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
            .disabled(!canUseVehicleControls)

            if model.authenticated, let inputs = model.throttleInputs {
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
            .disabled(!canUseVehicleControls)

            Button {
                model.writeThrottle()
            } label: {
                Label {
                    Text("写入设置")
                } icon: {
                    IconTile(symbol: "arrow.up.circle")
                }
            }
            .disabled(!canUseVehicleControls || !model.throttleLoaded || !model.throttle.calibrated)

            Button("恢复默认") { model.resetThrottle() }
                .disabled(!canUseVehicleControls || !model.throttleLoaded)
            Text("请先读取当前设置。松开点与全油门点必须不同才能启用，写入后请断电重启仪表。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 区域灯效与 25 km/h 表显

    private var extraLightingSection: some View {
        Group {
            DisclosureGroup("灯效（P 档 / 行车灯）") {
                zoneEditor(zone: 0, title: "P 档灯")
                zoneEditor(zone: 1, title: "行车灯")
                HStack(spacing: 18) {
                    Button("读取") { model.readLighting() }
                    Button("写入") { model.writeLighting() }
                        .disabled(!model.lightingLoaded)
                    Button("默认") { model.resetLighting() }
                    Spacer()
                }
                .buttonStyle(.borderless)
                .disabled(!canUseVehicleControls)
                Text("在「P 档灯」的模式中选择「呼吸」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.canUseMzMixControls {
                DisclosureGroup("25 km/h 表显修复") {
                    HStack(spacing: 18) {
                        Button("读取") { model.readDisplayCap() }
                        if let enabled = model.displayCapEnabled {
                            Button(enabled ? "恢复原厂表显" : "开启表显修复") { model.toggleDisplayCap() }
                        }
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canUseVehicleControls)
                    Text("需 DIS v601 灯效 v12、v13 或 v14。仅当刷写前已开启，才会在写入成功、同车重连并认证后恢复一次。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 功率诊断与峰值灯

    private var powerDiagnosticGroup: some View {
        DisclosureGroup("功率诊断", isExpanded: $showPowerDiagnostic) {
            powerPollingButton(.diagnostic)
            Button("读取功率快照") { model.readPowerDiagnostic() }
                .disabled(!canUseVehicleControls)
            if model.authenticated, let sample = model.powerSample {
                Text("归一化 \(sample.hasNormalized ? "\(sample.normalized)" : "无效") · 原始 \(sample.hasRaw ? "\(sample.raw)" : "无效") · 除数 \(sample.hasDivisor ? "\(sample.divisor)" : "无效")")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: showPowerDiagnostic) { expanded in
            if !expanded, model.powerPolling == .diagnostic { model.stopPowerPolling() }
        }
    }

    private var powerPeakGroup: some View {
        DisclosureGroup("功率峰值灯", isExpanded: $showPowerPeak) {
            powerPollingButton(.peak)
            powerPeakEditor
            HStack(spacing: 18) {
                Button("读取") { model.readPowerPeak() }
                Button("写入") { model.writePowerPeak() }
                    .disabled(model.powerPeak == nil)
                Button("清峰值") { model.clearPowerPeak() }
                Spacer()
            }
            .buttonStyle(.borderless)
            .disabled(!canUseVehicleControls)
            if model.authenticated, let peak = model.powerPeak {
                if peak.hasPercent, peak.percent < peak.settings.thresholdPercent {
                    Text("当前功率 \(peak.percent)% 低于触发阈值 \(peak.settings.thresholdPercent)%，暂不触发峰值灯。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("原始 \(peak.hasRaw ? "\(peak.raw)" : "—") · 峰值 \(peak.hasPeak ? "\(peak.peak)" : "—") · \(peak.hasPercent ? "\(peak.percent)%" : "—")")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: showPowerPeak) { expanded in
            if !expanded, model.powerPolling == .peak { model.stopPowerPolling() }
        }
    }

    private func powerPollingButton(_ target: AppModel.PowerPolling) -> some View {
        let active = model.powerPolling == target
        return VStack(alignment: .leading, spacing: 4) {
            Button(active ? "停止实时读取" : "开始实时读取") { model.togglePowerPolling(target) }
                .disabled(!active && !canUseVehicleControls)
            if active {
                Text(model.powerPollingError ?? "实时读取中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var powerPeakEditor: some View {
        let settings = model.powerPeakSettings
        let supportsModes = settings.protocolVersion == PowerPeak.version
        return Group {
            Toggle("启用", isOn: Binding(
                get: { settings.enabled },
                set: { model.setPowerPeakEnabled($0) }
            ))
            HStack {
                Text("阈值")
                Slider(value: Binding(
                    get: { Double(settings.thresholdPercent) },
                    set: { model.setPowerPeakThreshold(Int($0.rounded())) }
                ), in: 0...100, step: 1)
                Text("\(settings.thresholdPercent)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
            if supportsModes {
                advancedLightingMode("灯效", selection: Binding(
                    get: { settings.mode },
                    set: { model.setPowerPeakMode($0) }
                ))
            }
            if !supportsModes || settings.mode != LightingProtocol.rainbow {
                ColorPicker("颜色", selection: Binding(
                    get: { settings.color },
                    set: { model.setPowerPeakColor($0) }
                ), supportsOpacity: false)
            }
            if supportsModes && settings.mode == LightingProtocol.alternating {
                ColorPicker("第二组颜色", selection: Binding(
                    get: { settings.secondColor },
                    set: { model.setPowerPeakSecondColor($0) }
                ), supportsOpacity: false)
            }
            if supportsModes && settings.mode == LightingProtocol.strobe {
                frequencyStepper(settings.strobeHz, set: model.setPowerPeakFrequency)
            }
        }
        .disabled(!canUseVehicleControls || model.powerPeak == nil)
    }

    private func zoneEditor(zone: Int, title: String) -> some View {
        let state = model.lighting.state(zone)
        let supportsModes = model.lighting.protocolVersion == LightingProtocol.version
        let mode = Binding(
            get: { state.mode },
            set: { model.setLightingMode(zone: zone, mode: $0) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            if supportsModes {
                advancedLightingMode(title, selection: mode)
            } else {
                Picker(title, selection: mode) {
                    Text("单色").tag(LightingProtocol.solid)
                    Text("爆闪").tag(LightingProtocol.strobe)
                    Text("呼吸").tag(LightingProtocol.breathing)
                }
                .pickerStyle(.segmented)
            }
            if !supportsModes || state.mode != LightingProtocol.rainbow {
                ColorPicker("颜色", selection: Binding(
                    get: { state.color },
                    set: { model.setLightingColor(zone: zone, color: $0) }
                ), supportsOpacity: false)
            }
            if supportsModes && state.mode == LightingProtocol.alternating {
                ColorPicker("第二组颜色", selection: Binding(
                    get: { state.secondColor },
                    set: { model.setLightingSecondColor(zone: zone, color: $0) }
                ), supportsOpacity: false)
            }
            if supportsModes && state.mode == LightingProtocol.strobe {
                frequencyStepper(state.strobeHz) { model.setLightingFrequency(zone: zone, frequency: $0) }
            }
        }
        .disabled(!canUseVehicleControls || !model.lightingLoaded)
        .padding(.vertical, 2)
    }

    private func advancedLightingMode(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            Text("单色").tag(LightingProtocol.solid)
            Text("爆闪").tag(LightingProtocol.strobe)
            Text("呼吸").tag(LightingProtocol.breathing)
            Text("双色交替").tag(LightingProtocol.alternating)
            Text("彩虹").tag(LightingProtocol.rainbow)
        }
        .pickerStyle(.menu)
    }

    private func frequencyStepper(_ frequency: Int, set: @escaping (Int) -> Void) -> some View {
        Stepper("爆闪频率 \(frequency) Hz",
                value: Binding(get: { frequency }, set: set),
                in: LightingProtocol.minStrobeHz...LightingProtocol.maxStrobeHz)
    }

    // MARK: - MZ3 表显

    private var mz3Section: some View {
        DisclosureGroup("MZ3 速度显示") {
            Button { model.readMz3Speed() } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("读取速度显示状态")
                        if let mode = model.mz3SpeedDisplay {
                            Text(mode == .actual ? "显示实际速度" : "使用原厂表显")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    IconTile(symbol: "speedometer")
                }
            }
            .disabled(!model.canUseMz3Display || model.busy || model.extraBusy)

            Button { model.toggleMz3Speed() } label: {
                Label {
                    Text(model.mz3SpeedDisplay == .actual ? "恢复原厂表显" : "显示实际速度")
                } icon: {
                    IconTile(symbol: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(!model.canUseMz3Display || model.busy || model.extraBusy || model.mz3SpeedDisplay == nil)

            mz3FirmwareButton(.mz3SpeedToggleFirmware, symbol: "arrow.down.doc")
            mz3FirmwareButton(.mz3TftEgg, symbol: "sparkles")

            if !model.canUseMz3Display {
                Text("可提前下载固件。读取、切换表显或写入前，请连接并认证匹配的 MZ3 30。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func mz3FirmwareButton(_ kind: WriteKind, symbol: String) -> some View {
        if let entry = model.firmwareEntries.first(where: { !$0.history && $0.writeKind == kind }) {
            let state = model.firmwareState(entry)
            if state == "OK" {
                Button {
                    model.requestWrite(kind, entry: entry)
                } label: {
                    HStack(spacing: 10) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("写入 \(entry.label)")
                                Text(entry.file).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } icon: {
                            IconTile(symbol: symbol)
                        }
                        Spacer(minLength: 6)
                        FirmwareCheckBadge(status: state)
                    }
                }
                .disabled(!canWrite(kind, entry: entry))
            } else {
                FirmwarePrerequisiteButton(model: model, entry: entry)
                    .disabled(readingFirmware != nil)
            }
        }
    }
}

private struct VehicleSafetyBannerCard: View {
    @ObservedObject var model: AppModel
    let onGoToConnect: () -> Void

    private var needsProfileReview: Bool {
        model.selectedProfileNotice != nil
    }

    private var badgeText: String {
        if !model.connected { return "未连接" }
        if !model.authenticated { return "待认证" }
        if needsProfileReview { return "需核对车型" }
        return "已认证"
    }

    private var badgeColor: Color {
        if !model.connected { return .secondary }
        if !model.authenticated || needsProfileReview { return .orange }
        return .green
    }

    private var shieldSymbol: String {
        if !model.connected { return "bolt.horizontal.circle" }
        if !model.authenticated { return "lock.shield" }
        if needsProfileReview { return "exclamationmark.shield.fill" }
        return "checkmark.shield.fill"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(badgeColor.opacity(0.13))
                        .frame(width: 40, height: 40)
                    Image(systemName: shieldSymbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(badgeColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.connected ? model.deviceTitle : "未连接车辆")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let serial = model.identity?.serial {
                        Text(VehicleModelCatalog.visibleDeviceName(serial))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.connected ? "请先在「刷机」页完成认证" : "连接并认证后解锁安全调校")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)
                StatusPill(text: badgeText, color: badgeColor)
            }

            Divider()

            HStack(spacing: 8) {
                Text("目标车型")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(model.profile.rawValue)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.secondary.opacity(0.12))
                    )
                Spacer(minLength: 4)
                if !model.authenticated {
                    Button("去认证") { onGoToConnect() }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                } else if !needsProfileReview {
                    Text("请核对板型和版本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let warning = model.selectedProfileNotice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
            }
        }
        .padding(.vertical, 4)
    }
}

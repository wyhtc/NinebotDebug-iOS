import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    @StateObject private var model = AppModel()
    @State private var importingDIS = false
    @State private var importingTFT = false
    @State private var showBFG = false

    var body: some View {
        NavigationStack {
            Form {
                connectionSection
                authSection
                writeSection
                if model.profile.hasTFT {
                    tftSection
                } else if model.profile == .f2z110max {
                    tftUnavailableSection
                }
                if model.profile == .mz3_30 {
                    mz3Section
                }
                lightSection
                if model.profile == .mzmix2024 {
                    emergencySection
                    throttleLightSection
                    extraSection
                }
                if model.busy || !model.stage.isEmpty {
                    progressSection
                }
                bfgSection
                logSection
                aboutSection
            }
            .navigationTitle("No.9调试")
            .alert(item: $model.alert) { state in
                Alert(title: Text(state.title), message: Text(state.message), dismissButton: .default(Text("好")))
            }
            .fileImporter(isPresented: $importingDIS, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                handleImport(result, isTFT: false)
            }
            .fileImporter(isPresented: $importingTFT, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                handleImport(result, isTFT: true)
            }
            .onAppear { model.verifyProfile() }

        }
        .tint(.accentColor)
        .preferredColorScheme(model.appearance.colorScheme)
        .alert(item: $model.confirm) { state in
            Alert(
                title: Text(state.title),
                message: Text(state.message),
                primaryButton: state.destructive
                    ? .destructive(Text(state.confirmLabel)) { state.onConfirm() }
                    : .default(Text(state.confirmLabel)) { state.onConfirm() },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .sheet(isPresented: $model.showScanSheet) {
            ScanSheet(model: model)
        }
        .fullScreenCover(isPresented: $model.showDisclaimer) {
            DisclaimerView(
                onAccept: { model.acceptDisclaimer() },
                onCancel: { model.showDisclaimer = false },
                colorScheme: model.appearance.colorScheme
            )
        }
    }

    // MARK: - 步骤头

    private func stepHeader(_ index: Int, _ title: String, done: Bool, current: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().fill(done ? Color.green : (current ? Color.accentColor : Color.secondary.opacity(0.22)))
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Text("\(index)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(current ? .white : .secondary)
                }
            }
            .frame(width: 18, height: 18)
            Text(title)
        }
        .textCase(nil)
    }

    // MARK: - ① 连接

    private var connectionSection: some View {
        Section {
            if model.connected {
                LabeledContent("车辆", value: model.deviceTitle)
                if let serial = model.identity?.serial {
                    LabeledContent("序列号", value: serial)
                }
                LabeledContent("状态") {
                    Text(model.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                Button(role: .destructive) {
                    model.disconnect()
                } label: {
                    Label("断开连接", systemImage: "bolt.slash")
                }
            } else {
                LabeledContent("状态") {
                    Text(model.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                Button {
                    model.startScan()
                } label: {
                    Label {
                        HStack {
                            Text(model.scanning ? "扫描中…" : "扫描车辆")
                            Spacer()
                            Text("12 秒").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        IconTile(symbol: "dot.radiowaves.left.and.right")
                    }
                }
                .disabled(model.scanning)

                Button {
                    model.showScanner()
                } label: {
                    Label {
                        Text("设备列表")
                    } icon: {
                        IconTile(symbol: "list.bullet")
                    }
                }

                if model.lastDeviceID != nil {
                    Button {
                        model.reconnectLast()
                    } label: {
                        Label {
                            Text("直连上次设备")
                        } icon: {
                            IconTile(symbol: "arrow.triangle.2.circlepath")
                        }
                    }
                }
            }
        } header: {
            stepHeader(1, "连接", done: model.connected, current: !model.connected)
        } footer: {
            if !model.connected {
                Text("让仪表保持通电，扫描会持续 12 秒。")
            }
        }
    }

    // MARK: - ② 认证

    private var authSection: some View {
        Section {
            if !model.connected {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                    Text("连接车辆后可认证").foregroundStyle(.secondary)
                }
            } else if model.authenticated {
                LabeledContent("状态") {
                    Text("已认证").foregroundStyle(.green)
                }
                Button {
                    model.loginWithSavedKey()
                } label: {
                    Label {
                        Text("重新认证")
                    } icon: {
                        IconTile(symbol: "arrow.clockwise")
                    }
                }
                if model.hasSavedKey {
                    Button(role: .destructive) {
                        model.forgetKey()
                    } label: {
                        Label("删除本机密钥", systemImage: "trash")
                    }
                }
            } else {
                LabeledContent("车端密钥", value: model.identity?.savedKey == true ? "已保存" : "未保存")
                LabeledContent("本机密钥", value: model.hasSavedKey ? "Keychain" : "无")

                Button {
                    model.pair()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("临时配对")
                            Text("60 秒内按下车辆按键").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        IconTile(symbol: "key.horizontal")
                    }
                }
                .disabled(model.identity == nil || model.busy)

                Button {
                    model.loginWithSavedKey()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("使用本机密钥登录")
                            Text("发送 0x5D 认证帧").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        IconTile(symbol: "person.badge.key")
                    }
                }
                .disabled(!model.hasSavedKey || model.busy)

                Button {
                    Task {
                        do { _ = try await model.client.readIdentity() }
                        catch { model.alert = AlertState(title: "读取失败", message: error.localizedDescription) }
                    }
                } label: {
                    Label {
                        Text("重新读取身份")
                    } icon: {
                        IconTile(symbol: "person.text.rectangle")
                    }
                }
                .disabled(model.busy)

                if model.hasSavedKey {
                    Button(role: .destructive) {
                        model.forgetKey()
                    } label: {
                        Label("删除本机密钥", systemImage: "trash")
                    }
                }
            }
        } header: {
            stepHeader(2, "认证", done: model.authenticated, current: model.connected && !model.authenticated)
        } footer: {
            if model.connected && !model.authenticated {
                Text("身份读取成功后，车辆需要临时配对或本机密钥认证。")
            }
        }
    }

    private var firmwareRows: [FirmwareAsset] {
        FirmwareCatalog.all(for: model.profile)
    }

    private func checkOK(_ asset: FirmwareAsset) -> Bool {
        model.checks[asset.fileName] == "OK"
    }

    private func checkLabel(_ asset: FirmwareAsset) -> String {
        guard let value = model.checks[asset.fileName] else { return "待校验" }
        return value == "OK" ? "已校验" : "校验失败"
    }

    private func checkColor(_ asset: FirmwareAsset) -> Color {
        guard let value = model.checks[asset.fileName] else { return .secondary }
        return value == "OK" ? .green : .red
    }

    // MARK: - ③ 写入

    private var writeSection: some View {
        Section {
            Picker(selection: Binding(
                get: { model.profile },
                set: { model.profile = $0; model.persistProfile(); model.verifyProfile() }
            )) {
                ForEach(FirmwareProfile.allCases) { profile in
                    Text(profile.rawValue).tag(profile)
                }
            } label: {
                Label {
                    Text("固件型号")
                } icon: {
                    IconTile(symbol: "shippingbox")
                }
            }

            if model.authenticated {
                ForEach(firmwareRows, id: \.fileName) { asset in
                    HStack(spacing: 10) {
                        Image(systemName: checkOK(asset) ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(checkOK(asset) ? .green : .red)
                        Text(asset.label).font(.subheadline)
                        Spacer()
                        Text(checkLabel(asset))
                            .font(.caption)
                            .foregroundStyle(checkColor(asset))
                    }
                }
                Button {
                    model.verifyProfile()
                } label: {
                    Label {
                        Text("重新校验内置固件")
                    } icon: {
                        IconTile(symbol: "checkmark.shield")
                    }
                }

                if model.profile.hasStock {
                    Button {
                        model.requestWrite(.disStock)
                    } label: {
                        writeLabel("恢复原厂固件", FirmwareCatalog.stock(for: model.profile).fileName, symbol: "arrow.down.doc")
                    }
                    .disabled(!canWrite)
                }

                Button {
                    model.requestWrite(.disSpeed)
                } label: {
                    writeLabel("写入显示解锁",
                               model.profile.isThirdPartySpeed ? "第三方上传固件" : "只改显示限速",
                               symbol: "speedometer")
                }
                .disabled(!canWrite)

                if model.profile == .mzmix2024 {
                    Button {
                        model.requestWrite(.lightingFirmware)
                    } label: {
                        writeLabel("写入灯效固件 v7", "DIS v601 专用，刷完才有灯光设置", symbol: "lightbulb.led")
                    }
                    .disabled(!canWrite)
                }

                if model.profile == .f2z110max {
                    Button {
                        model.requestWrite(.disRescue)
                    } label: {
                        writeLabel("F2Z 救砖固件", "MZ2024 兼容层，仅限被引导层拒绝时", symbol: "bandage")
                    }
                    .disabled(!canWrite)
                }

                if model.profile.hasVoltageOptions {
                    Button {
                        model.requestWrite(.disVoltageStock)
                    } label: {
                        writeLabel("原厂 + 时间电压",
                                   FirmwareCatalog.voltage(for: model.profile, stock: true)?.fileName,
                                   symbol: "clock")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.disVoltageUnlock)
                    } label: {
                        writeLabel("显示解锁 + 时间电压",
                                   FirmwareCatalog.voltage(for: model.profile, stock: false)?.fileName,
                                   symbol: "clock.badge.checkmark")
                    }
                    .disabled(!canWrite)
                }

                Button {
                    importingDIS = true
                } label: {
                    Label {
                        Text(model.customDIS.map { "自定义 DIS：\($0.name)" } ?? "选择自定义 DIS 文件")
                    } icon: {
                        IconTile(symbol: "folder")
                    }
                }

                if model.customDIS != nil {
                    Button(role: .destructive) {
                        model.requestWrite(.customDIS)
                    } label: {
                        Label("写入自定义 DIS", systemImage: "exclamationmark.triangle")
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                    Text("完成认证后解锁写入").foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                FirmwareHashView(model: model)
            } label: {
                Label {
                    Text("固件哈希")
                } icon: {
                    IconTile(symbol: "number")
                }
            }

            NavigationLink {
                FirmwareDiffView(model: model)
            } label: {
                Label {
                    Text("固件对比")
                } icon: {
                    IconTile(symbol: "arrow.left.arrow.right")
                }
            }
        } header: {
            stepHeader(3, "写入 · DIS 0x01", done: false, current: model.authenticated)
        } footer: {
            if model.authenticated {
                if (model.profile == .nzmix || model.profile == .f90m) {
                    Text("该方案为第三方上传固件，容器格式与板型兼容性未经作者验证，写入前请自行确认。")
                } else {
                    Text(model.selfTestOK == true
                         ? "内置固件已按上游 SHA-256 校验；写入前两次确认，过程中保持 App 在前台。"
                         : "协议自检未通过，写入不可用（在「关于」里运行）。")
                }
            } else {
                Text("可以先选好固件型号，认证后即可写入。")
            }
        }
    }

    private func writeLabel(_ title: String, _ subtitle: String?, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } icon: {
            IconTile(symbol: symbol)
        }
    }

    private var canWrite: Bool {
        model.authenticated && !model.busy && model.selfTestOK == true
    }

    // MARK: - TFT

    private var tftSection: some View {
        Section {
            Button {
                model.requestWrite(.tftStock)
            } label: {
                writeLabel("恢复 TFT 原厂",
                           FirmwareCatalog.tft(for: model.profile)?.fileName,
                           symbol: "rectangle.on.rectangle")
            }
            .disabled(!canWrite)

            Button {
                importingTFT = true
            } label: {
                Label {
                    Text(model.customTFT.map { "自定义 TFT：\($0.name)" } ?? "选择自定义 TFT 文件")
                } icon: {
                    IconTile(symbol: "folder")
                }
            }

            if model.customTFT != nil {
                Button(role: .destructive) {
                    model.requestWrite(.customTFT)
                } label: {
                    Label("写入自定义 TFT", systemImage: "exclamationmark.octagon")
                }
            }
        } header: {
            Text("TFT · 板 0x23")
        } footer: {
            Text("TFT 写错可能导致仪表无法启动。")
        }
    }

    private var tftUnavailableSection: some View {
        Section {
            Text("F2z 110 Max 没有 TFT 资产，只提供 DIS 2401 原厂与显示解锁。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("TFT")
        }
    }

    // MARK: - 灯条

    private var lightSection: some View {
        Section {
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

            DisclosureGroup("高级") {
                Toggle("第 4 字节固定 255", isOn: $model.rgbForceWhiteChannel)
                Toggle("使用无应答写", isOn: Binding(
                    get: { !model.rgbUseResponseWrite },
                    set: { model.rgbUseResponseWrite = !$0 }
                ))
            }
        } header: {
            Text("灯条")
        } footer: {
            Text(model.authenticated
                 ? "命令即时生效；换颜色不变说明车机固件不接受自定义灯色。"
                 : "连接并认证后才能发送。")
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
    }

    private var emergencySection: some View {
        Section {
            Toggle("紧急制动双闪", isOn: Binding(
                get: { model.emergencyEnabled },
                set: { model.setEmergencyEnabled($0) }
            ))
            .disabled(!model.authenticated || !model.connected)

            HStack {
                Text("触发阈值")
                Slider(value: Binding(
                    get: { Double(model.emergencyThreshold) },
                    set: { model.emergencyThreshold = Int($0.rounded()) }
                ), in: 50...600, step: 10)
                Text("-\(model.emergencyThreshold)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }

            LabeledContent("状态") {
                Text(model.emergencyState)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }

            LabeledContent("本次最低 raw") {
                Text(model.emergencyMinRaw.map { "\($0)" } ?? "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(model.emergencyMinRaw.map { $0 < 0 } == true ? .orange : .secondary)
            }
            LabeledContent("采样次数", value: "\(model.emergencySamples)")

            if let last = model.emergencyLastTrigger {
                LabeledContent("上次触发", value: last.formatted(date: .omitted, time: .standard))
            }

            Button("试闪一次（验证灯效）") {
                model.triggerEmergencyFlash(raw: -model.emergencyThreshold, manual: true)
            }
            .disabled(model.busy || !model.authenticated)

            Button("重置统计") { model.resetEmergencyStats() }
        } header: {
            Text("紧急制动双闪")
        } footer: {
            if !model.connected {
                Text("连接并可先设置参数；认证通过后才能开启监测。")
            } else if !model.authenticated {
                Text("车辆尚未认证，完成「认证」后才能开启监测。")
            } else {
                Text("监测期间每 200ms 读一次功率。刹车时电机回馈制动会让 raw 变负，低于阈值就触发：行车灯切红色爆闪 3 秒后自动恢复。阈值越大越难触发。")
            }
        }
    }

    private var throttleLightSection: some View {
        Section {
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
        } header: {
            Text("灯光 · 油门爆闪")
        } footer: {
            Text(model.authenticated
                 ? "需要先刷「灯效固件 v7」。松开点与全油门点必须不同才能启用；写入后请断电重启仪表。"
                 : "连接并认证后才能读取或写入油门设置。")
        }
    }

    private var extraSection: some View {
        Section {
            DisclosureGroup("灯效（P 档 / 行车灯）") {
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

            DisclosureGroup("P 档呼吸灯") {
                ColorPicker("颜色", selection: Binding(
                    get: { Color(red: Double(model.pBreathe.r)/255, green: Double(model.pBreathe.g)/255, blue: Double(model.pBreathe.b)/255) },
                    set: { model.setPBreatheColor($0) }
                ), supportsOpacity: false)
                HStack(spacing: 18) {
                    Button("读取") { model.readPBreathe() }
                    Button("写入") { model.writePBreathe() }
                    Button("默认") { model.resetPBreathe() }
                    Spacer()
                }
                .buttonStyle(.borderless)
            }

            DisclosureGroup("功率诊断") {
                Button("读取功率快照") { model.readPowerDiagnostic() }
                if let sample = model.powerSample {
                    Text("归一化 \(sample.hasNormalized ? "\(sample.normalized)" : "无效") · 原始 \(sample.hasRaw ? "\(sample.raw)" : "无效") · 除数 \(sample.hasDivisor ? "\(sample.divisor)" : "无效")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup("功率峰值灯") {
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
                ColorPicker("颜色", selection: Binding(
                    get: { model.powerPeakSettings.color },
                    set: { model.setPowerPeakColor($0) }
                ), supportsOpacity: false)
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
                }
            }
        } header: {
            Text("灯效与诊断")
        } footer: {
            Text("这些命令需要 DIS v601 灯效固件，未刷时车端不会应答。")
        }
    }

    private func zoneEditor(zone: Int, title: String) -> some View {
        let state = model.lighting.state(zone)
        return VStack(alignment: .leading, spacing: 6) {
            Picker(title, selection: Binding(
                get: { state.mode },
                set: { model.setLightingMode(zone: zone, mode: $0) }
            )) {
                Text("单色").tag(0)
                Text("爆闪").tag(1)
                Text("呼吸").tag(2)
            }
            .pickerStyle(.segmented)
            ColorPicker("颜色", selection: Binding(
                get: { state.color },
                set: { model.setLightingColor(zone: zone, color: $0) }
            ), supportsOpacity: false)
        }
        .padding(.vertical, 2)
    }

    private var mz3Section: some View {
        Section {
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
        } header: {
            Text("MZ3 速度显示 · 0xFE")
        } footer: {
            Text("先刷「可控速度显示固件」，再用开关切换。切换后回读校验，参数不一致会提示。")
        }
    }

    private var bfgSection: some View {
        Section {
            Button {
                if model.connected { model.disconnect() }
                showBFG = true
            } label: {
                Label {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("电量校准（BFG）")
                            Text("读取/校准电池参数，含写入前的备份与复核")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                } icon: {
                    IconTile(symbol: "battery.100.bolt")
                }
            }
        } header: {
            Text("电量校准")
        } footer: {
            Text("打开时会先断开当前连接，避免同一台车被两条链路同时占用。")
        }
    }

    // MARK: - 进度

    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(Int(model.progress * 100))%")
                        .font(.title3.bold())
                        .monospacedDigit()
                    Spacer()
                    Text(model.progressDetail).font(.caption).foregroundStyle(.secondary)
                }
                ProgressView(value: model.progress)
                Text(model.stage).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } header: {
            Text("写入进度")
        }
    }

    // MARK: - 日志

    private var logSection: some View {
        Section {
            NavigationLink {
                LogView(model: model)
            } label: {
                Label {
                    HStack {
                        Text("运行日志")
                        Spacer()
                        Text("\(model.logLines.count) 行").foregroundStyle(.secondary)
                    }
                } icon: {
                    IconTile(symbol: "text.alignleft")
                }
            }
            if let last = model.logLines.last {
                Text(last)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } header: {
            Text("日志")
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section {
            LabeledContent("版本", value: "2.8.4")
            Picker("外观", selection: Binding(
                get: { model.appearance },
                set: { model.appearance = $0; model.persistAppearance() }
            )) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            NavigationLink {
                SavedKeysView(model: model)
            } label: {
                Label {
                    HStack {
                        Text("已保存密钥")
                        Spacer()
                        Text("\(model.savedKeys.count)").foregroundStyle(.secondary)
                    }
                } icon: {
                    IconTile(symbol: "key.fill")
                }
            }

            Button {
                model.runSelfTest()
            } label: {
                Label {
                    Text("协议自检")
                } icon: {
                    IconTile(symbol: "checkmark.seal")
                }
            }

            if !model.selfTestLines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(model.selfTestLines.indices, id: \.self) { index in
                        Text(model.selfTestLines[index])
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let ok = model.selfTestOK {
                        Text(ok ? "自检通过" : "自检失败")
                            .font(.caption.bold())
                            .foregroundStyle(ok ? .green : .red)
                    }
                }
                .padding(.vertical, 2)
            }

            NavigationLink {
                DisclaimerDocumentView(colorScheme: model.appearance.colorScheme)
            } label: {
                Label {
                    Text("免责声明")
                } icon: {
                    IconTile(symbol: "exclamationmark.shield")
                }
            }
        } header: {
            Text("关于")
        } footer: {
            Text("基于上游 Android 2.8.4 的 SwiftUI + CoreBluetooth 移植。固件写入有风险，请确认车型与固件包匹配。")
        }
    }

    // MARK: - 文件导入

    private func handleImport(_ result: Result<[URL], Error>, isTFT: Bool) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let data = try FirmwareCatalog.loadExternal(url: url)
                if isTFT {
                    model.customTFT = CustomFirmware(name: url.lastPathComponent, data: data)
                } else {
                    model.customDIS = CustomFirmware(name: url.lastPathComponent, data: data)
                }
                model.appendLog("[FW] 加载\(isTFT ? "TFT" : "DIS") \(url.lastPathComponent) (\(data.count) 字节)")
            } catch {
                model.alert = AlertState(title: "无法读取文件", message: error.localizedDescription)
            }
        case .failure(let error):
            model.alert = AlertState(title: "选择文件失败", message: error.localizedDescription)
        }
    }
}

struct IconTile: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor)
            )
    }
}

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    @StateObject private var model = AppModel()
    @AppStorage("fold.foldAdvanced") private var foldAdvanced = false
    @AppStorage("fold.foldLighting") private var foldLighting = false
    @AppStorage("fold.foldF7") private var foldF7 = false
    @AppStorage("fold.foldPowerDiag") private var foldPowerDiag = false
    @AppStorage("fold.foldPowerPeak") private var foldPowerPeak = false
    @State private var importingDIS = false
    @State private var importingTFT = false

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
                if model.profile == .mzmix2024 {
                    lightSection
                }
                if model.profile == .mzmix2024 {
                    Button {
                        model.requestWrite(.tftPowerPanel)
                    } label: {
                        writeLabel("TFT 功率面板 v17", FirmwareCatalog.mzMixPowerPanelV17.fileName, symbol: "gauge.with.dots.needle.67percent")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV38)
                    } label: {
                        writeLabel("TFT 氮气卡片 v38", FirmwareCatalog.mzMixNosV38.fileName, symbol: "bolt.fill")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV45)
                    } label: {
                        writeLabel("TFT 氮气卡片 v45（存储修正·推荐）", FirmwareCatalog.mzMixNosV45.fileName, symbol: "checkmark.seal.fill")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV47)
                    } label: {
                        writeLabel("TFT 氮气卡片 v47（比例充能·推荐）", FirmwareCatalog.mzMixNosV47.fileName, symbol: "chart.bar.fill")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV44)
                    } label: {
                        writeLabel("TFT 氮气卡片 v44（时间驱动）", FirmwareCatalog.mzMixNosV44.fileName, symbol: "timer")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV43)
                    } label: {
                        writeLabel("TFT 氮气卡片 v43（单帧进入·推荐）", FirmwareCatalog.mzMixNosV43.fileName, symbol: "bolt.circle.fill")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV42)
                    } label: {
                        writeLabel("TFT 氮气卡片 v42（迟滞版·推荐）", FirmwareCatalog.mzMixNosV42.fileName, symbol: "bolt.circle.fill")
                    }
                    .disabled(!canWrite)
                    Button {
                        model.requestWrite(.tftNosV39)
                    } label: {
                        writeLabel("TFT 氮气探针 v39（不改信号）", FirmwareCatalog.mzMixNosV39Probe.fileName, symbol: "stethoscope")
                    }
                    .disabled(!canWrite)
                    throttleLightSection
                    extraSection
                }
                if model.busy || !model.stage.isEmpty {
                    progressSection
                }
                batterySection
                debugConsoleSection
                logSection
                aboutSection
            }
            .disabled(model.busy)
            .overlay(alignment: .top) {
                if model.busy {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.8)
                        Text("正在写入固件，请勿操作或离开页面")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(Int(model.progress * 100))%")
                            .font(.caption.monospacedDigit())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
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
            .onAppear {
                model.verifyProfile()
                model.checkForUpdate()
            }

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
            .disabled(model.busy)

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
                    model.verifyProfile(force: true)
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
                               model.profile.isThirdPartySpeed ? "第三方用户上传" : "只改显示限速",
                               symbol: "speedometer")
                }
                .disabled(!canWrite)

                if model.profile == .mzmix2024 {
                    Button {
                        model.requestWrite(.lightingFirmware)
                    } label: {
                        writeLabel("写入灯效固件 v14", lightingStatusText(model), symbol: "lightbulb.led")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.lightingV5)
                    } label: {
                        writeLabel("写入灯效解锁 v5（测试）",
                                   "25 解锁 + 固定 90% 基准 + 紫/黄",
                                   symbol: "bolt.fill")
                    }
                    .disabled(!canWrite)
                }

                if model.profile == .f2z110 {
                    Button {
                        model.requestWrite(.disRescue)
                    } label: {
                        writeLabel("F2Z 救砖固件", "MZ2024 兼容层，仅限被引导层拒绝时", symbol: "bandage")
                    }
                    .disabled(!canWrite)
                }

                if model.profile == .nzmix {
                    Button {
                        model.requestWrite(.nzmixBoost)
                    } label: {
                        writeLabel("写入 NZMIX 加速爆闪固件", "加速紫色爆闪解25 · 第三方用户上传", symbol: "bolt.fill")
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
                    Text("该方案为第三方用户上传固件，容器格式与板型兼容性未经作者验证，写入前请自行确认。")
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

            DisclosureGroup("高级", isExpanded: $foldAdvanced) {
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
                 ? "需要先刷「灯效固件 v14」。松开点与全油门点必须不同才能启用；写入后请断电重启仪表。"
                 : "连接并认证后才能读取或写入油门设置。")
        }
    }

    private var extraSection: some View {
        Section {
            DisclosureGroup("灯效（P 档 / 行车灯）", isExpanded: $foldLighting) {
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

            DisclosureGroup("仪表显示修复（F7）", isExpanded: $foldF7) {
                LabeledContent("状态") {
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
                Text("刷了带解锁的灯效固件：重启仪表自动恢复开启，点「关闭」只在本次上电有效。\n原厂固件：仅改内存，重启后恢复关闭。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup("功率诊断", isExpanded: $foldPowerDiag) {
                Button("读取功率快照") { model.readPowerDiagnostic() }
                if let sample = model.powerSample {
                    Text("归一化 \(sample.hasNormalized ? "\(sample.normalized)" : "无效") · 原始 \(sample.hasRaw ? "\(sample.raw)" : "无效") · 除数 \(sample.hasDivisor ? "\(sample.divisor)" : "无效")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup("功率峰值灯", isExpanded: $foldPowerPeak) {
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
        } header: {
            Text("灯效与诊断")
        } footer: {
            Text("这些命令需要 DIS v601 灯效固件，未刷时车端不会应答。")
        }
    }

    private func zoneEditor(zone: Int, title: String) -> some View {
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

    private var batterySection: some View {
        Section {
            if let profile = model.batteryProfile {
                LabeledContent("当前") {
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
                    .fontWeight(.semibold)
            }
            .disabled(!model.authenticated || model.batteryBusy)
        } header: {
            Text("电池容量")
        } footer: {
            Text(model.authenticated
                 ? "改写计量模块的容量档与电压档。写错会让电量、续航与充电指示失真，写入前会自动保存读取值用于「恢复」。"
                 : "连接并认证后可读取或写入。")
        }
    }

    private func lightingStatusText(_ model: AppModel) -> String {
        switch model.lightingFirmwareReady {
        case .some(true): return "当前 DIS：灯效 v14 已就绪"
        case .some(false): return "当前 DIS：未检测到 v14，刷完才有灯光设置"
        case .none: return "DIS v601 专用，刷完才有灯光设置"
        }
    }

    private var debugConsoleSection: some View {
        Section {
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
        } footer: {
            Text("手动发帧用于排查：回应必须是同一命令 +3（读 0x01 → 回 0x04，写 0x02 → 回 0x05）。写错寄存器可能让仪表异常，慎用。")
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
            LabeledContent("版本", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") + " b" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))
            Button {
                model.checkForUpdate(manual: true)
            } label: {
                Label {
                    Text("检查更新")
                } icon: {
                    IconTile(symbol: "arrow.triangle.2.circlepath")
                }
            }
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
            Text("基于上游 Android 2.9.0 的 SwiftUI + CoreBluetooth 移植。固件写入有风险，请确认车型与固件包匹配。")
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

// ci cache probe: 114444

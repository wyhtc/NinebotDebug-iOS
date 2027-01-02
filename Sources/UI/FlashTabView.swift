import SwiftUI
import UIKit

struct FlashTabView: View {
    private enum FirmwareBoardTab: String, CaseIterable, Identifiable {
        case dis = "DIS 仪表"
        case tft = "TFT 彩屏"
        var id: String { rawValue }
    }

    @ObservedObject var model: AppModel
    let readingFirmware: FirmwareImportTarget?
    let firmwareImportError: (target: FirmwareImportTarget, message: String)?
    let activeUpdate: ReleaseUpdateBanner?
    let onPickFirmware: (FirmwareImportTarget) -> Void

    #if THEME_STORE
    @State private var selectedTheme: NTMFile?
    #endif
    @State private var selectedBoard: FirmwareBoardTab = .dis
    @State private var showProfilePicker = false

    private var canUseVehicleControls: Bool {
        model.connected && model.authenticated && model.isOperationIdle
    }

    private func canWrite(_ kind: WriteKind) -> Bool {
        readingFirmware == nil && model.isOperationIdle && model.writeRestriction(kind) == nil
    }

    var body: some View {
        CompatNavigationHiddenStack {
            UpForm {
                if let activeUpdate {
                    UpSection { activeUpdate }
                }

                if !model.firmwareUpdates.isEmpty {
                    UpSection { FirmwareUpdateNotice(model: model, importing: readingFirmware != nil) }
                }

                vehicleCardSection

                if !model.writingFirmware, model.vehicleSession != nil, let record = model.interruptedWrite {
                    interruptedWriteSection(record)
                }

                if !model.stage.isEmpty {
                    progressSection
                }

                #if THEME_STORE
                PostFlashStatusView(model: model)

                UpSection {
                    NavigationLink {
                        UpPushedPage(title: "主题市场与上传") { ThemeUploadView(model: model, file: $selectedTheme) }
                    } label: {
                        writeLabel("主题市场与上传", selectedTheme?.name ?? "主题预览与导入、智能续航、仪表存储",
                                   symbol: "paintpalette.fill", tint: .purple)
                    }
                    .accessibilityIdentifier("themeUploadEntry")
                    .disabled(!model.isOperationIdle || readingFirmware != nil)
                }
                #endif

                profileSection
                firmwareBoardSection
            }
            .sheet(isPresented: $showProfilePicker) {
                ProfilePickerSheet(selected: model.profile) { profile in
                    model.selectFirmwareProfile(profile)
                }
            }
        }
    }

    // MARK: - 车辆连接与认证卡片

    private var vehicleCardSection: some View {
        UpSection {
            if model.connected {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill((model.authenticated ? Color.green : Color.orange).opacity(0.13))
                                .frame(width: 44, height: 44)
                            Image(systemName: model.authenticated ? "checkmark.shield.fill" : "lock.shield.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(model.authenticated ? .green : .orange)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.deviceTitle)
                                .font(.headline)
                                .lineLimit(1)
                            if let serial = model.identity?.serial {
                                Text(VehicleModelCatalog.visibleDeviceName(serial))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(model.status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)

                        StatusPill(
                            text: model.authenticated ? "已认证" : "待认证",
                            color: model.authenticated ? .green : .orange
                        )
                    }

                    if model.identity?.serial != nil {
                        Text(model.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                if !model.authenticated {
                    LabeledRow("车端 / 本机密钥") {
                        Text("\(model.identity?.savedKey == true ? "已存" : "无") / \(model.hasSavedKey ? "Keychain" : "无")")
                            .font(.caption)
                    }

                    Button {
                        model.pair()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("临时配对")
                                Text("60 秒内按下车辆按键").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            IconTile(symbol: "key.horizontal", tint: .orange)
                        }
                    }
                    .disabled(model.identity == nil || !model.isOperationIdle)

                    Button {
                        model.loginWithSavedKey()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("使用本机密钥登录")
                                Text("发送 0x5D 认证帧").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            IconTile(symbol: "person.badge.key", tint: .accentColor)
                        }
                    }
                    .disabled(!model.hasSavedKey || !model.isOperationIdle)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.accentColor.opacity(0.11))
                                .frame(width: 44, height: 44)
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("未连接车辆")
                                .font(.headline)
                            Text(model.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        StatusPill(text: model.scanning ? "扫描中" : "离线", color: model.scanning ? .accentColor : .secondary)
                    }

                    HStack(spacing: 10) {
                        Button {
                            model.startScan()
                        } label: {
                            HStack(spacing: 6) {
                                if model.scanning {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "magnifyingglass")
                                }
                                Text(model.scanning ? "扫描中…" : "扫描车辆")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.isOperationIdle || model.scanning)

                        if model.lastDeviceID != nil {
                            Button {
                                model.reconnectLast()
                            } label: {
                                Label("直连上次", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.subheadline.weight(.medium))
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!model.isOperationIdle)
                        }
                    }
                }
                .padding(.vertical, 4)

                Button {
                    model.showScanner()
                } label: {
                    Label {
                        Text("从设备列表选择")
                    } icon: {
                        IconTile(symbol: "list.bullet", tint: .secondary)
                    }
                }
                .disabled(!model.isOperationIdle)
            }
        } footer: {
            if !model.connected {
                Text("保持仪表通电，扫描持续 12 秒。右上角可随时打开设备列表。")
            } else if !model.authenticated {
                Text("完成认证后解锁固件写入与车辆调校，更多操作在右上角菜单。")
            }
        }
    }

    // MARK: - 断点续传与进度

    private func interruptedWriteSection(_ record: FirmwareResume) -> some View {
        let item = model.firmwareIndex.entries.first {
            $0.profile == record.profileName && $0.writeKind == record.kind && $0.sha256 == record.sha256
        }
        let label = record.isCustom ? record.kind.logTitle : item?.displayName ?? "SHA-256 " + record.sha256.prefix(16)
        return UpSection {
            VStack(alignment: .leading, spacing: 6) {
                Label("上次写入未完成 · 约 \(record.percent)%", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("\(record.profileName) · \(label) · \(record.transport?.rawValue ?? "蓝牙")")
                    .font(.subheadline)
                Text(record.kind.isTFT ? "由仪表确认是否有可用断点，无断点时从头传输。" : "DIS 将从第一包重新传输。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if record.isCustom {
                    Text("请选用相同文件，SHA-256 前缀 \(record.sha256.prefix(16))。")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)

            HStack(spacing: 12) {
                Button("核对并继续") { model.reviewInterruptedWrite() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Spacer()
                Button("忽略记录", role: .destructive) { model.dismissInterruptedWrite() }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
            }
            .disabled(!model.isOperationIdle)
        }
    }

    private var progressSection: some View {
        let t = model.otaTelemetry
        return UpSection {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(model.progress * 100))%")
                        .font(.title2.bold())
                        .monospacedDigit()
                    if !t.transportLabel.isEmpty {
                        StatusPill(
                            text: t.transportLabel,
                            color: model.writingFirmware ? .accentColor : (model.progress >= 1 ? .green : .secondary)
                        )
                    }
                    Spacer()
                    Text(t.hasData ? "\(t.packetIndex)/\(t.packetCount) 包" : model.progressDetail)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: min(1, max(0, model.progress)))

                if t.hasData {
                    HStack(spacing: 8) {
                        telemetryMetricBox(
                            title: "已写入 / 总大小",
                            value: t.formattedSentAndTotal,
                            sub: "\(t.sentBytes) / \(t.totalBytes) B"
                        )
                        telemetryMetricBox(
                            title: "实时速率",
                            value: t.formattedSpeed,
                            sub: "\(t.packetSize) B/包"
                        )
                    }
                    HStack(spacing: 8) {
                        telemetryMetricBox(
                            title: "已耗时 / 剩余",
                            value: "\(t.formattedElapsed) / \(t.etaText)",
                            sub: t.firmwareTitle.isEmpty ? "固件传输" : t.firmwareTitle
                        )
                        telemetryMetricBox(
                            title: "数据包进度",
                            value: "\(t.packetIndex) / \(t.packetCount)",
                            sub: model.writingFirmware ? "前台防息屏中" : "已结束"
                        )
                    }
                }

                Text(model.stage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } header: {
            Text(model.writingFirmware ? "实时传输参数" : "传输进度")
        }
    }

    private func telemetryMetricBox(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(sub)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

    // MARK: - 车型与固件校验

    private var profileSection: some View {
        UpSection {
            Button {
                showProfilePicker = true
            } label: {
                HStack {
                    Label {
                        Text("目标车型")
                    } icon: {
                        IconTile(symbol: "shippingbox", tint: .accentColor)
                    }
                    Spacer()
                    Text(model.profile.rawValue)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("固件型号")
            .accessibilityValue(model.profile.rawValue)
            .disabled(!model.isOperationIdle || readingFirmware != nil)

            if let warning = model.selectedProfileNotice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(warning)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }

            HStack {
                Button {
                    Task { await model.refreshFirmwareIndex() }
                } label: {
                    Label("刷新固件目录", systemImage: "arrow.clockwise")
                }.buttonStyle(.borderless).disabled(!model.canManageFirmware || readingFirmware != nil)
                Spacer()
                if model.refreshingFirmware {
                    ProgressView()
                } else {
                    Button("重新校验") { model.verifyProfile(force: true) }
                        .buttonStyle(.borderless).disabled(!model.canManageFirmware)
                }
            }
            if !model.firmwareNotice.isEmpty {
                Text(model.firmwareNotice).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("车型与固件目录")
        } footer: {
            Text("先联网下载，校验后可离线使用。左滑已下载的固件可更新或删除。")
            if let note = model.profile.manualFirmwareWriteNote {
                Text(note)
            }
        }
    }

    // MARK: - 固件写入（DIS / TFT 分段切换，保持首屏清爽）

    private var firmwareBoardSection: some View {
        UpSection {
            Picker("固件目标", selection: $selectedBoard.animation(.easeInOut(duration: 0.18))) {
                ForEach(FirmwareBoardTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.preparingTFT || model.writingFirmware || readingFirmware != nil)

            if selectedBoard == .dis {
                disRows
            } else {
                tftRows
            }
        } header: {
            Text(selectedBoard == .dis ? "DIS 仪表写入" : "TFT 彩屏写入 · 板 0x23")
        } footer: {
            if model.authenticated {
                if model.selfTestOK != true {
                    Text("协议自检未通过，写入不可用。请在「设置」中运行协议自检。")
                } else if model.batteryProtection == .disabled {
                    Text(model.batteryProtection.warning + "请核对仪表型号和固件版本。")
                        .foregroundStyle(.orange)
                } else {
                    Text("文件校验通过不代表车型兼容。请核对仪表型号和固件版本，车辆电量须高于 \(FirmwareWriteBattery.cutoff)%。")
                }
            } else {
                Text("可先选择车型或本地文件，认证后才能写入。")
            }
            if selectedBoard == .tft {
                VStack(alignment: .leading, spacing: 4) {
                    if model.profile == .f2z110max {
                        Text("F2z 110 Max 暂无可下载的 TFT，可导入自定义 TFT 文件。")
                    } else if model.profile == .mmax2 {
                        Text(FirmwareCatalog.mmax2TftStockNote)
                        Text(FirmwareCatalog.mmax2TftCardToggle262Note)
                        #if THEME_STORE && !NTM_LOCAL
                        Text("标注「主题固件」的两个测试版支持八槽主题上传，投屏小窗默认开启。仅在 QEMU 验证，实车兼容性待验证。")
                        #endif
                        Text("v2.5.17 参考包基于 M3 95C TFT，显示已在 QEMU 验证，MMAX2 110P 实车兼容性待验证。仅限已认证的 1RDA 车辆写入。")
                    } else if model.profile == .mzmix2024 {
                        Text(FirmwareCatalog.mzMixThemeWarning)
                    } else if !model.profile.hasTFT {
                        Text("\(model.profile.rawValue) 暂无可下载的 TFT 固件，可导入自定义 TFT 文件。")
                    }
                    Text(model.tftWriteTransport == .wifi
                         ? "Wi-Fi 通道需先连仪表热点，核对固件并确认升级后开始写入。"
                         : "写入前请确认固件适用于这块屏幕。")
                }
            }
        }
    }

    @ViewBuilder
    private var disRows: some View {
        Picker("DIS 分包", selection: $model.fastDISRequested) {
            Text("128 B · 标准").tag(false)
            Text("224 B · 实验").tag(true)
        }
        .disabled(!model.isOperationIdle || readingFirmware != nil || model.disStandardOnly)
        if model.disStandardOnly || model.fastDISRequested {
            Text("F90M 固定使用 128 B。连接不支持 224 B 时将自动使用 128 B。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        FirmwareDownloadRows(model: model, isTFT: false, importing: readingFirmware != nil)
            .id(model.profile)
        firmwareImportButton(for: .dis)

        if model.authenticated, model.customDIS != nil {
            Button(role: .destructive) {
                model.requestWrite(.customDIS)
            } label: {
                Label("写入自定义 DIS", systemImage: "exclamationmark.triangle")
            }
            .disabled(!canWrite(.customDIS))
            if model.customDIS?.isF2ZLighting == true, let reason = model.writeRestriction(.customDIS) {
                Text(reason).font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var tftRows: some View {
        LabeledRow("传输通道") {
            Picker("TFT 写入通道", selection: $model.tftWriteTransport) {
                ForEach(TftWriteTransport.allCases, id: \.self) { transport in
                    Text(transport.rawValue).tag(transport)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 160)
            .disabled(!model.isOperationIdle)
        }

        if model.authenticated {
            if model.tftWriteTransport == .wifi {
                tftWiFiStatusRow

                Button {
                    model.checkTftWiFiConnection()
                } label: {
                    HStack(spacing: 10) {
                        writeLabel(
                            testingWiFi ? "正在测试连接…" : "检查 TFT Wi-Fi 连接",
                            "连接仪表热点，测试 TCP \(TftWiFiOta.tcpPort) 连通性，不发送固件",
                            symbol: "speedometer",
                            tint: .blue
                        )
                        Spacer(minLength: 6)
                        if testingWiFi {
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                }
                .disabled(!canUseVehicleControls)

                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    writeLabel("本地网络与权限设置", "Wi-Fi 不通时检查本地网络开关", symbol: "gearshape", tint: .secondary)
                }
                .disabled(!model.isOperationIdle)
            }

        }

        FirmwareDownloadRows(model: model, isTFT: true, importing: readingFirmware != nil)
            .id(model.profile)
        firmwareImportButton(for: .tft)

        if model.authenticated, model.customTFT != nil {
            Button(role: .destructive) {
                model.requestWrite(.customTFT)
            } label: {
                Label("写入自定义 TFT", systemImage: "exclamationmark.octagon")
            }
            .disabled(!canWrite(.customTFT))
        }
    }

    // MARK: - 辅助方法

    private var testingWiFi: Bool {
        if case .checking = model.tftWiFiLinkState { return !model.preparingTFT && !model.writingFirmware }
        return false
    }

    @ViewBuilder
    private var tftWiFiStatusRow: some View {
        switch model.tftWiFiLinkState {
        case .idle:
            EmptyView()
        case .checking(let message):
            HStack(spacing: 10) {
                ProgressView().scaleEffect(0.85)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在检测 TFT Wi-Fi 通道")
                        .font(.subheadline.weight(.semibold))
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
        case .connected(let ssid, let host, let report):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(report != nil ? "上次 TCP 测试通过" : "上次仪表热点连接成功")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                        Text("\(ssid) · \(host):\(TftWiFiOta.tcpPort)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let avg = report?.avgMs {
                        StatusPill(text: "\(avg) ms · \(report?.qualityLabel ?? "")", color: .green)
                    }
                }

                if let report, let avg = report.avgMs, let minMs = report.minMs, let maxMs = report.maxMs {
                    HStack(spacing: 8) {
                        telemetryMetricBox(
                            title: "平均连接耗时",
                            value: "\(avg) ms",
                            sub: "质量：\(report.qualityLabel)"
                        )
                        telemetryMetricBox(
                            title: "最小 / 最大",
                            value: "\(minMs) / \(maxMs) ms",
                            sub: "成功 \(report.samples.count)/\(report.attempts)"
                        )
                    }
                    Text(report.testedAt, format: .dateTime.month().day().hour().minute().second())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    let seq = report.samples.enumerated().map { "#\($0.offset + 1): \($0.element)ms" }.joined(separator: "  ")
                    Text("逐次采样：\(seq)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        case .failed(let message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("上次 TFT Wi-Fi 连接失败")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func writeLabel(_ title: String, _ subtitle: String?, symbol: String, tint: Color = .accentColor) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } icon: {
            IconTile(symbol: symbol, tint: tint)
        }
    }

    private func firmwareImportButton(for target: FirmwareImportTarget) -> some View {
        let name = target.rawValue
        let firmware = target == .tft ? model.customTFT : model.customDIS
        return Group {
            Button {
                onPickFirmware(target)
            } label: {
                HStack(spacing: 10) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            if readingFirmware == target {
                                Text("正在读取 \(name) 文件…")
                            } else {
                                Text(firmware.map { "已选 \(name)：\($0.name)" } ?? "导入自定义 \(name) 文件")
                                    .lineLimit(1)
                                if let label = firmware?.knownLabel {
                                    Text("已识别：\(label)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if firmware == nil, let error = firmwareImportError, error.target == target {
                                    Text(error.message)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    } icon: {
                        IconTile(symbol: "folder", tint: .accentColor)
                    }
                    Spacer(minLength: 6)
                    if let firmware, readingFirmware != target {
                        FirmwareCheckBadge(status: firmware.containerChecked ? "OK" : "容器异常")
                    }
                }
            }
            .disabled(!model.isOperationIdle || readingFirmware != nil)

            if let firmware, readingFirmware != target {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(firmware.size) B")
                        Text("·")
                        Text("SHA-256 \(firmware.sha256.prefix(16))…")
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)

                    Text(firmware.containerStatus)
                        .font(.caption2)
                        .foregroundStyle(firmware.containerChecked ? Color.secondary : Color.orange)

                    if let config = firmware.f2zLighting {
                        Text("\(config.summary) · \(config.displayNote)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if target == .tft, model.authenticated,
                       let reason = model.writeRestriction(.customTFT) {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct ProfilePickerSheet: View {
    let selected: FirmwareProfile
    let onSelect: (FirmwareProfile) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatNavigationStack {
            List {
                ForEach(FirmwareProfile.allCases) { profile in
                    Button {
                        onSelect(profile)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.rawValue)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(profile.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if profile == selected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }
}

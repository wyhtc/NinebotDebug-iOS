import SwiftUI

// MARK: - 上游 2.8.7 设计令牌（取自 AppUi.java）

enum Up {
    // 取自安卓端 AppUi.java 的设计令牌（#101216 背景 / #191C22 卡片 / #2C313A 描边 / #EE4B58 主色）
    private static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }

    static let bg = dyn(0x101216, 0xF2F3F5)
    static let surface = dyn(0x191C22, 0xFFFFFF)
    static let surfaceAlt = dyn(0x22262D, 0xE9EBEF)
    static let border = dyn(0x2C313A, 0xD6DAE1)
    static let text = dyn(0xF4F6FA, 0x14161A)
    static let muted = dyn(0x929BAA, 0x5F6875)
    static let accent = dyn(0xEE4B58, 0xD3303E)
    static let ink = Color.white
    static let accentSoft = accent.opacity(0.15)
    static let disabledText = dyn(0x626B78, 0xA5ACB8)
    static let error = dyn(0xFF9F9F, 0xC62828)
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - 基础组件

struct UpCard<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Up.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Up.border, lineWidth: 1)
            )
    }
}

struct UpSectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Up.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 18)
            .padding(.bottom, 8)
    }
}

struct UpButton: View {
    let title: String
    var subtitle: String? = nil
    var accent: Bool = false
    var height: CGFloat = 56
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(enabled ? (accent ? Up.ink : Up.text) : Up.disabledText)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(enabled ? (accent ? Up.ink.opacity(0.75) : Up.muted) : Up.disabledText.opacity(0.8))
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(enabled ? (accent ? Up.accent : Up.surfaceAlt) : Up.surfaceAlt)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct UpOperationRow: View {
    let title: String
    var subtitle: String? = nil
    var enabled: Bool = true
    var minHeight: CGFloat = 64
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(enabled ? Up.text : Up.disabledText)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(enabled ? Up.muted : Up.disabledText.opacity(0.8))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? Up.muted : Up.disabledText.opacity(0.6))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Up.surfaceAlt)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct UpCollapsible<Content: View>: View {
    let title: String
    var initiallyOpen = false
    @ViewBuilder var content: Content

    @State private var open = false
    @State private var didSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: open ? 10 : 0) {
            MARK: - 上游 2.8.7 设计令牌（取自 AppUi.java）

enum Up {
    // 取自安卓端 AppUi.java 的设计令牌（#101216 背景 / #191C22 卡片 / #2C313A 描边 / #EE4B58 主色）
    private static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }

    static let bg = dyn(0x101216, 0xF2F3F5)
    static let surface = dyn(0x191C22, 0xFFFFFF)
    static let surfaceAlt = dyn(0x22262D, 0xE9EBEF)
    static let border = dyn(0x2C313A, 0xD6DAE1)
    static let text = dyn(0xF4F6FA, 0x14161A)
    static let muted = dyn(0x929BAA, 0x5F6875)
    static let accent = dyn(0xEE4B58, 0xD3303E)
    static let ink = Color.white
    static let accentSoft = accent.opacity(0.15)
    static let disabledText = dyn(0x626B78, 0xA5ACB8)
    static let error = dyn(0xFF9F9F, 0xC62828)
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - 基础组件

struct UpCard<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Up.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Up.border, lineWidth: 1)
            )
    }
}

struct UpSectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Up.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 18)
            .padding(.bottom, 8)
    }
}

struct UpButton: View {
    let title: String
    var subtitle: String? = nil
    var accent: Bool = false
    var height: CGFloat = 56
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(enabled ? (accent ? Up.ink : Up.text) : Up.disabledText)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(enabled ? (accent ? Up.ink.opacity(0.75) : Up.muted) : Up.disabledText.opacity(0.8))
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(enabled ? (accent ? Up.accent : Up.surfaceAlt) : Up.surfaceAlt)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct UpOperationRow: View {
    let title: String
    var subtitle: String? = nil
    var enabled: Bool = true
    var minHeight: CGFloat = 64
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(enabled ? Up.text : Up.disabledText)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(enabled ? Up.muted : Up.disabledText.opacity(0.8))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? Up.muted : Up.disabledText.opacity(0.6))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Up.surfaceAlt)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct UpCollapsible<Content: View>: View {
    let title: String
    var initiallyOpen = false
    @ViewBuilder var content: Content

    @State private var open = false
    @State private var didSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: open ? 10 : 0) {
            Button {
                open.toggle()
            } label: {
                HStack {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Up.text)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Up.muted)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Up.surfaceAlt))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(open ? "已展开" : "已收起")

            if open {
                content
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: open)
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            open = initiallyOpen
        }
    }
}

struct UpPill: View {
    let text: String
    let active: Bool
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(active ? Up.accent : Up.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(active ? Up.accentSoft : Up.surfaceAlt)
            )
    }
}

// MARK: - 主界面

struct UpstreamReplicaView: View {
    @ObservedObject var model: AppModel
    @State private var page = 0
    @State private var showSettings = false
    @State private var showLog = false
    @State private var showImporter = false
    @State private var importIsTFT = true

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                ZStack {
                    vehiclePage
                        .frame(width: geo.size.width)
                        .offset(x: page == 0 ? 0 : -geo.size.width)
                        .allowsHitTesting(page == 0)
                    firmwarePage
                        .frame(width: geo.size.width)
                        .offset(x: page == 1 ? 0 : geo.size.width)
                        .allowsHitTesting(page == 1)
                }
                .frame(width: geo.size.width, alignment: .leading)
            }
            .clipped()
            .animation(.easeInOut(duration: 0.26), value: page)
            statusPanel
            bottomNav
        }
        .background(Up.bg.ignoresSafeArea())
        .preferredColorScheme(model.appearance.colorScheme)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            handleImport(result, isTFT: importIsTFT)
        }
        .sheet(isPresented: $showSettings) {
            UpSettingsSheet(model: model, showLog: $showLog)
        }
        .sheet(isPresented: $showLog) {
            UpLogSheet(model: model)
        }
    }

    /// 从 Info.plist 读取，随每次构建自动更新（如 2.8.8.109 → 2.8.8）
    /// 头部胶囊只显示版本号本身（如 2.9.0），不带 build
    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    /// 设置页里的完整版本（版本 + build），排查问题时用
    static var fullVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) b\(b)"
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("NINEBOT DEBUG")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(1.8)
                    .foregroundStyle(Up.muted)
                Text(page == 0 ? "我的车辆" : "固件中心")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Up.text)
            }
            Spacer()
            Text(Self.appVersion)
                .font(.system(size: 12))
                .foregroundStyle(Up.muted)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(Up.surface))
                .overlay(Capsule().stroke(Up.border, lineWidth: 1))
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 16)
    }

    // MARK: 车辆页

    private var vehiclePage: some View {
        ScrollView {
            VStack(spacing: 0) {
                connectionHero
                UpSectionLabel(text: "车型方案")
                modelCard
                if model.profile == .mzmix2024 {
                    UpCollapsible(title: "灯光") {
                        UpCard(padding: 16) {
                            UpLightingZoneEditor(model: model, zone: LightingProtocol.parking)
                            Divider().padding(.vertical, 6)
                            UpLightingZoneEditor(model: model, zone: LightingProtocol.running)
                            HStack(spacing: 10) {
                                UpSmallButton(title: "读取") { model.readLighting() }
                                UpSmallButton(title: "写入") { model.writeLighting() }
                                UpSmallButton(title: "默认") { model.resetLighting() }
                                Spacer()
                            }
                            .padding(.top, 8)
                        }
                    }
                    .padding(.top, 12)
                    UpCollapsible(title: "灯效") {
                        UpDiagnosticsContent(model: model)
                    }
                    .padding(.top, 10)
                }

                batteryPanel
                debugPanel
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private var connectionHero: some View {
        UpCard {
            HStack {
                Text("车辆连接")
                    .font(.system(size: 12))
                    .foregroundStyle(Up.muted)
                Spacer()
                UpPill(text: model.authenticated ? "已认证" : model.connected ? "连接中" : "未连接",
                       active: model.authenticated)
            }

            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Up.surfaceAlt)
                        .frame(width: 60, height: 60)
                    Image(systemName: "scooter")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(model.connected ? Up.accent : Up.muted)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.connected ? model.deviceTitle : "尚未连接车辆")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Up.text)
                        .lineLimit(1)
                    Text(model.connected
                         ? (model.identity.map { "SN \($0.serial)" } ?? "正在读取身份…")
                         : "开启蓝牙，发现附近车辆")
                        .font(.system(size: 12))
                        .foregroundStyle(Up.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 16)

            UpButton(title: model.scanning ? "扫描中…" : (model.connected ? "重新扫描" : "扫描车辆"),
                     accent: true, height: 76,
                     enabled: !model.scanning) {
                model.startScan()
            }
            .padding(.top, 16)

            HStack(spacing: 10) {
                UpButton(title: "设备列表", height: 44) { model.showScanner() }
                UpButton(title: "直连上次设备", height: 44,
                         enabled: model.lastDeviceID != nil) { model.reconnectLast() }
            }
            .padding(.top, 10)

            if model.connected {
                HStack(spacing: 10) {
                    if model.authenticated {
                        UpButton(title: "断开连接", height: 44) { model.disconnect() }
                    } else {
                        UpButton(title: "使用本机密钥登录", height: 44) { model.loginWithSavedKey() }
                        UpButton(title: "临时配对", height: 44) { model.pair() }
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    private var modelCard: some View {
        UpCard(padding: 16) {
            HStack {
                Text(model.profile.rawValue)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Up.text)
                Spacer()
                Menu {
                    ForEach(FirmwareProfile.allCases, id: \.self) { profile in
                        Button(profile.rawValue) { model.setProfile(profile) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("切换")
                            .font(.system(size: 12))
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Up.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Up.bg))
                }
            }
        }
    }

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

    private var batteryPanel: some View {
        VStack(spacing: 0) {
            UpSectionLabel(text: "电池容量")

        UpCard(padding: 16) {
            Text(model.batteryProfile.map {
                "\(model.batteryVoltage)V · \(String(format: "%.1f", Double(BfgProfileCatalog.expectedCore($0)) / 1000))Ah"
            } ?? "尚未读取")
                .font(.system(size: 13))
                .foregroundStyle(Up.muted)
            HStack(spacing: 10) {
                UpButton(title: "读取", height: 44) { model.readBatteryCapacity() }
                UpButton(title: "恢复", height: 44) { model.restoreBatteryCapacity() }
                UpButton(title: "写入", height: 44, enabled: model.authenticated) {
                    model.confirmBatteryWrite()
                }
            }
            .padding(.top, 12)
        }

                }
    }

    private var debugPanel: some View {
        VStack(spacing: 0) {
            UpSectionLabel(text: "调试台")

        UpCard(padding: 16) {
            TextField("5AA5013E10010002", text: $model.debugHex)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Up.text)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Up.surfaceAlt))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Up.border, lineWidth: 1))

            HStack(spacing: 10) {
                UpButton(title: "发送", height: 44, enabled: model.authenticated) {
                    model.sendDebugFrame()
                }
                Menu {
                    Button("0x01 仪表") { model.debugModule = 0x01 }
                    Button("0x10 计量") { model.debugModule = 0x10 }
                    Button("0x04 车机") { model.debugModule = 0x04 }
                } label: {
                    Text(model.debugModule == 0x01 ? "0x01" : model.debugModule == 0x10 ? "0x10" : "0x04")
                        .font(.system(size: 12))
                        .foregroundStyle(Up.muted)
                        .frame(width: 58, height: 44)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Up.surfaceAlt))
                }
                TextField("00", text: $model.debugIndex)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Up.text)
                    .multilineTextAlignment(.center)
                    .frame(width: 52, height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Up.surfaceAlt))
                UpButton(title: "读寄存器", height: 44, enabled: model.authenticated) {
                    model.readDebugRegister()
                }
            }
            .padding(.top, 10)

            if !model.debugReply.isEmpty {
                Text(model.debugReply)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Up.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.top, 8)
            }
        }
        }
    }

    // MARK: 固件页

    private var firmwarePage: some View {
        ScrollView {
            VStack(spacing: 0) {
                if model.profile == .mzmix2024 {
                    VStack(spacing: 6) {
                        UpButton(title: "刷入灯效固件 v14",
                                 accent: true, height: 56,
                                 enabled: model.authenticated) {
                            model.requestWrite(.lightingFirmware)
                        }
                        HStack(spacing: 6) {
                            Circle()
                                .fill(model.lightingFirmwareReady == true ? Up.accent
                                      : model.lightingFirmwareReady == false ? Color(hex: 0xE0A040) : Up.muted)
                                .frame(width: 6, height: 6)
                            Text(model.lightingFirmwareReady == true ? "当前 DIS：灯效 v14 已就绪"
                                 : model.lightingFirmwareReady == false ? "当前 DIS：未检测到 v14"
                                 : "认证后自动检测灯效固件")
                                .font(.system(size: 11))
                                .foregroundStyle(Up.muted)
                            Spacer()
                        }
                    }
                    .padding(.top, 14)

                    UpOperationRow(title: "刷入灯效解锁 v5（本机魔改）",
                                   subtitle: "基于上游灯效 v14（Settings 版）魔改 · 25 解锁 + 固定 5700 W 基准 + 紫/黄 · 仅限 MzMix 2024 且电流匹配",
                                   enabled: model.authenticated) {
                        model.requestWrite(.lightingV5)
                    }
                    .padding(.top, 10)
                }

                if model.profile == .nzmix {
                    UpOperationRow(title: "写入 NZMIX 加速爆闪固件",
                                   subtitle: "加速紫色爆闪解25 · 第三方用户上传",
                                   enabled: model.authenticated) {
                        model.requestWrite(.nzmixBoost)
                    }
                    .padding(.top, 10)
                }

                if model.profile.hasStock {
                    UpButton(title: "恢复仪表控制器 DIS",
                             subtitle: "恢复原厂固件",
                             height: 64, enabled: model.authenticated) {
                        model.requestWrite(.disStock)
                    }
                    .padding(.top, 10)
                }

                UpButton(title: "恢复显示屏 TFT",
                         subtitle: "恢复原厂固件",
                         height: 64, enabled: model.authenticated && model.profile.hasTFT) {
                    model.requestWrite(.tftStock)
                }
                .padding(.top, 10)

                // 与该方案相关的其余操作直接列出，不再折叠
                if model.profile == .f2z110 {
                    UpOperationRow(title: "写入 F2z 110 救砖固件",
                                   subtitle: "MZ2024 兼容层 · 仅在引导层拒绝 raw 固件时使用",
                                   enabled: model.authenticated) {
                        model.requestWrite(.disRescue)
                    }
                    .padding(.top, 10)
                }
                if model.profile.hasSpeed {
                    UpOperationRow(title: "写入 DIS 显示解锁",
                                   subtitle: FirmwareCatalog.speed(for: model.profile).fileName,
                                   enabled: model.authenticated) {
                        model.requestWrite(.disSpeed)
                    }
                    .padding(.top, 10)
                }
                if model.profile == .mz3_30 {
                    UpOperationRow(title: "写入 MZ3 可控速度显示固件",
                                   enabled: model.authenticated) {
                        model.requestWrite(.mz3SpeedToggleFirmware)
                    }
                    .padding(.top, 12)

                    UpOperationRow(title: "写入 MZ3 TFT 彩蛋版 v607",
                                   enabled: model.authenticated) {
                        model.requestWrite(.mz3TftEgg)
                    }
                    .padding(.top, 10)

                    HStack(spacing: 10) {
                        UpSmallButton(title: "读 0xFE 状态") { model.readMz3Speed() }
                        if let t = model.mz3Toggle {
                            UpSmallButton(title: t.unlocked ? "锁定速度显示" : "解锁速度显示") {
                                model.setMz3Speed(!t.unlocked)
                            }
                        }
                        Spacer()
                    }
                    .padding(.top, 10)

                    if let t = model.mz3Toggle {
                        Text(t.unlocked ? "速度显示：已解锁（raw 0x\(String(format: "%04X", t.raw))）"
                             : "速度显示：已锁定（raw 0x\(String(format: "%04X", t.raw))）")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Up.muted)
                            .padding(.top, 6)
                    }
                }
                if model.profile == .mzmix2024 {
                    UpOperationRow(title: "TFT 功率面板 v17",
                                   subtitle: FirmwareCatalog.mzMixPowerPanelV17.fileName,
                                   enabled: model.authenticated) {
                        model.requestWrite(.tftPowerPanel)
                    }
                    .padding(.top, 10)
                }

                UpOperationRow(title: model.customDIS.map { "自定义 DIS：\($0.name)" } ?? "选择自定义 DIS 文件",
                               enabled: true) {
                    importIsTFT = false
                    showImporter = true
                }
                .padding(.top, 10)

                UpOperationRow(title: model.customTFT.map { "自定义 TFT：\($0.name)" } ?? "选择自定义 TFT 文件",
                               enabled: true) {
                    importIsTFT = true
                    showImporter = true
                }
                .padding(.top, 10)

                if model.customTFT != nil {
                    UpOperationRow(title: "写入自定义 TFT（高风险）",
                                   enabled: model.authenticated) {
                        model.requestWrite(.customTFT)
                    }
                    .padding(.top, 10)
                }

                UpCollapsible(title: "运行日志") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近 \(min(200, model.logLines.count)) 条")
                                .font(.system(size: 11))
                                .foregroundStyle(Up.muted)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = model.logLines.joined(separator: "\n")
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.on.doc").font(.system(size: 10, weight: .semibold))
                                    Text("复制全部").font(.system(size: 11, weight: .medium))
                                }
                                .foregroundStyle(Up.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Up.accentSoft))
                            }
                            .buttonStyle(.plain)
                        }
                        Text(model.logLines.suffix(200).joined(separator: "\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Up.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 15).fill(Up.surface))
                }
                .padding(.top, 10)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: 状态条

    private var statusPanel: some View {
        VStack(spacing: 0) {
            if model.busy || !model.stage.isEmpty {
                VStack(spacing: 8) {
                    HStack {
                        Text(model.stage.isEmpty ? "写入中" : model.stage)
                            .font(.system(size: 12))
                            .foregroundStyle(Up.text)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(model.progress * 100))%")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(Up.accent)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Up.surfaceAlt)
                            Capsule().fill(Up.accent)
                                .frame(width: max(2, geo.size.width * model.progress))
                        }
                    }
                    .frame(height: 6)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.authenticated ? Up.accent : Up.muted)
                        .frame(width: 7, height: 7)
                    Text(model.status)
                        .font(.system(size: 12))
                        .foregroundStyle(Up.muted)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
            }
        }
        .background(Up.bg)
    }

    // MARK: 底部导航

    private var bottomNav: some View {
        HStack(spacing: 0) {
            navItem(0, "车辆", "scooter")
            navItem(1, "固件", "square.and.arrow.down")
            Button {
                showSettings = true
            } label: {
                navLabel("设置", "slider.horizontal.3", selected: false)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 7)
        .padding(.bottom, 9)
        .background(Up.bg)
    }

    private func navItem(_ index: Int, _ title: String, _ icon: String) -> some View {
        Button {
            page = index
        } label: {
            navLabel(title, icon, selected: page == index)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    private func navLabel(_ title: String, _ icon: String, selected: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(selected ? Up.accent : Up.muted)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(selected ? Up.accent : Up.muted)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(selected ? Up.surface : Color.clear)
        )
    }
}

// MARK: - 设置页

struct UpSettingsSheet: View {
    @ObservedObject var model: AppModel
    @Binding var showLog: Bool
    @State private var showDisclaimer = false
    @State private var showFull = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    UpSectionLabel(text: "外观")
                    UpCard(padding: 16) { UpAppearancePicker(model: model) }
                    .padding(.bottom, 10)

                    UpSectionLabel(text: "维护")
                    UpButton(title: "完整功能（灯效/功率/诊断）", height: 52) { showFull = true }
                        .padding(.bottom, 10)
                    UpButton(title: "检查更新", height: 52) { model.checkForUpdate(manual: true) }
                        .padding(.bottom, 10)
                    UpButton(title: "协议自检", height: 52) { model.runSelfTest() }
                    UpCollapsible(title: "已保存密钥") {
                        UpSavedKeysList(model: model)
                    }
                    .padding(.top, 10)
                    .onAppear { model.refreshSavedKeys() }
                    Button {
                        showDisclaimer = true
                    } label: {
                        HStack {
                            Text("免责声明")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Up.text)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Up.muted)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 52)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Up.surfaceAlt))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
                    .sheet(isPresented: $showDisclaimer) {
                        NavigationStack {
                            DisclaimerDocumentView(colorScheme: model.appearance.colorScheme)
                                .toolbar {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button("关闭") { showDisclaimer = false }.foregroundStyle(Up.accent)
                                    }
                                }
                        }
                        .preferredColorScheme(model.appearance.colorScheme)
                    }

                    Text("版本 \(UpstreamReplicaView.fullVersion)")
                        .font(.system(size: 11))
                        .foregroundStyle(Up.muted)
                        .padding(.top, 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("固件写入有风险，请确认车型与固件包匹配。")
                        .font(.system(size: 11))
                        .foregroundStyle(Up.muted)
                        .padding(.top, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(24)
            }
            .background(Up.bg.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }.foregroundStyle(Up.accent)
                }
            }
        }
        .preferredColorScheme(model.appearance.colorScheme)
        .fullScreenCover(isPresented: $showFull) {
            RootView(model: model, onClose: {
                showFull = false
                dismiss()
            })
        }
    }
}

// MARK: - 日志页

struct UpLogSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.logLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Up.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .padding(16)
            }
            .background(Up.bg.ignoresSafeArea())
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }.foregroundStyle(Up.accent)
                }
            }
        }
        .preferredColorScheme(model.appearance.colorScheme)
    }
}

import SwiftUI

struct ScanSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("scan.showUnnamed") private var showUnnamed = false
    @State private var showNameAlert = false
    @State private var nameDraft = ""

    var body: some View {
        CompatNavigationStack {
            List {
                Section {
                    Toggle("显示未命名的 BLE 设备", isOn: $showUnnamed)
                    Button {
                        nameDraft = model.nameOverride
                        showNameAlert = true
                    } label: {
                        HStack {
                            Text("手动广播名")
                            Spacer()
                            Text(model.nameOverride.isEmpty ? "未设置" : model.nameOverride)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if model.scanning {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在扫描，请让仪表保持通电…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(displayHits) { hit in
                    Button {
                        model.connect(hit)
                        dismiss()
                    } label: {
                        row(hit)
                    }
                }

                if displayHits.isEmpty && !model.scanning {
                    Text("没有发现车辆。缩短距离后重试；NBNavi 导航通道会被忽略。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("选择车辆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("重新扫描") { model.startScan(unfiltered: showUnnamed) }
                        .disabled(model.scanning)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if model.hits.isEmpty { model.startScan() }
            }
            .alert("手动广播名", isPresented: $showNameAlert) {
                TextField("例如 0WDAJ2436J0619", text: $nameDraft)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("使用") {
                    model.nameOverride = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                }
                Button("清除", role: .destructive) { model.nameOverride = "" }
                Button("取消", role: .cancel) {}
            } message: {
                Text("广播里读不到 SN 时，在这里填车身铭牌上的 14/15 位序列号，连接后会用它派生密钥。")
            }
        }
        .preferredColorScheme(model.appearance.colorScheme)
    }

    private var displayHits: [ScanHit] {
        showUnnamed ? model.hits : model.hits.filter { $0.isVehicleCandidate || $0.modelLabel != nil }
    }

    private func row(_ hit: ScanHit) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "scooter")
                .font(.system(size: 18))
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                if let label = hit.modelLabel {
                    Text(label).font(.subheadline.weight(.semibold))
                }
                Text(hit.name.isEmpty ? "(未命名)" : hit.name)
                    .font(.caption.monospaced())
                    .foregroundStyle(hit.modelLabel == nil ? .primary : .secondary)
                Text("\(hit.rssi) dBm · \(hit.shortIdentifier)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

enum DisclaimerCopy {
    static let points: [String] = [
        "本工具会通过 BLE 向仪表写入 DIS / TFT 固件，写入内容会改变车辆行为，包括速度显示上限。",
        "仅在你拥有该车辆、并了解当地法规的前提下使用。解除限速可能违反电动自行车强制标准，并影响保险与事故责任认定。",
        "写入前必须确认目标板 ID、车型方案与固件包一致；过程中保持供电，不要熄火或远离蓝牙范围。",
        "写错固件、断电或信号中断都可能导致仪表无法启动；历史上有实验包使 TFTAPP 与仪表本地 BLE 服务失效。",
        "第三方用户上传固件不受本应用作者控制，请自行确认来源与哈希。",
        "本项目源码免费公开。如果你为它付过钱，那是转卖者收取的费用，与开发者无关；任何转卖或盈利行为都不代表本项目的授权。",
    ]
}

struct DisclaimerView: View {
    let onAccept: () -> Void
    let onCancel: () -> Void
    var colorScheme: ColorScheme? = nil
    @State private var agreed = false

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("固件写入免责声明")
                        .font(.title3.bold())
                    ForEach(DisclaimerCopy.points, id: \.self) { text in
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(Color.orange).frame(width: 5, height: 5).padding(.top, 6)
                            Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Toggle("我已阅读并理解上述风险，确认在自有车辆上操作", isOn: $agreed)
                        .font(.footnote)
                        .padding(.top, 6)
                }
                .padding(20)
            }
            .navigationTitle("免责声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("退出") { onCancel() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("进入应用") { onAccept() }.disabled(!agreed)
                }
            }
        }
        .preferredColorScheme(colorScheme)
    }
}

struct DisclaimerDocumentView: View {
    var colorScheme: ColorScheme? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(DisclaimerCopy.points, id: \.self) { text in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(Color.orange).frame(width: 5, height: 5).padding(.top, 6)
                        Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("免责声明")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(colorScheme)
    }
}

import SwiftUI
import UIKit

extension RootView {
    // MARK: - 步骤头

    func stepHeader(_ index: Int, _ title: String, done: Bool, current: Bool) -> some View {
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

    var connectionSection: some View {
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

    var authSection: some View {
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

    var firmwareRows: [FirmwareAsset] {
        FirmwareCatalog.all(for: model.profile)
    }

    func checkOK(_ asset: FirmwareAsset) -> Bool {
        model.checks[asset.fileName] == "OK"
    }

    func checkLabel(_ asset: FirmwareAsset) -> String {
        guard let value = model.checks[asset.fileName] else { return "待校验" }
        return value == "OK" ? "已校验" : "校验失败"
    }

    func checkColor(_ asset: FirmwareAsset) -> Color {
        guard let value = model.checks[asset.fileName] else { return .secondary }
        return value == "OK" ? .green : .red
    }
}

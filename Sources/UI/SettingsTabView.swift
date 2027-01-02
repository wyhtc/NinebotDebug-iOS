import SwiftUI

struct SettingsTabView: View {
    @ObservedObject var model: AppModel
    let installedVersion: AppVersion?
    let activeUpdate: ReleaseUpdateBanner?

    var body: some View {
        CompatNavigationHiddenStack {
            UpForm {
                if let banner = activeUpdate {
                    UpSection { banner }
                }

                UpSection {
                    NavigationLink {
                        UpPushedPage(title: "运行日志") { LogView(model: model) }
                    } label: {
                        Label {
                            HStack {
                                Text("运行日志")
                                Spacer()
                                Text("\(model.logLines.count) 行")
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            IconTile(symbol: "text.alignleft", tint: .accentColor)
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

                UpSection {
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
                        UpPushedPage(title: "已保存密钥") {
                            SavedKeysView(model: model)
                                .disabled(!model.isOperationIdle)
                        }
                    } label: {
                        Label {
                            HStack {
                                Text("已保存密钥")
                                Spacer()
                                Text("\(model.savedKeys.count)")
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            IconTile(symbol: "key.fill", tint: .orange)
                        }
                    }
                    .disabled(!model.isOperationIdle)
                } header: {
                    Text("外观与安全")
                }

                UpSection {
                    NavigationLink {
                        UpPushedPage(title: "主题工坊") {
                            WorkshopView(model: model)
                                .disabled(!model.isOperationIdle)
                        }
                    } label: {
                        Label {
                            HStack {
                                Text("主题工坊")
                                Spacer()
                                Text("网页内核")
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            IconTile(symbol: "paintpalette.fill", tint: .purple)
                        }
                    }
                    .disabled(!model.isOperationIdle)
                } header: {
                    Text("实验")
                } footer: {
                    Text("MzMix 2024 半彩屏 v341 的主题与壁纸工坊：界面与生成算法沿用 ninebot-web，固件写入走后原生蓝牙通道。")
                }

                UpSection {
                    Toggle(isOn: Binding(
                        get: { model.batteryProtection == .enabled },
                        set: { model.requestBatteryProtection($0) }
                    )) {
                        Label {
                            Text("低电量保护")
                        } icon: {
                            IconTile(symbol: "battery.25", tint: model.batteryProtection == .enabled ? .green : .orange)
                        }
                    }
                    .disabled(model.vehicleSession == nil || !model.isOperationIdle || model.confirm != nil)
                    .accessibilityIdentifier("lowBatteryProtection")
                } header: {
                    Text("写入保护")
                } footer: {
                    if model.batteryProtection == .enabled {
                        Text("车辆电量不高于 \(FirmwareWriteBattery.cutoff)% 时，禁止写入 DIS、TFT、电池档位和诊断寄存器。连接车辆并完成认证后可调整。")
                    } else {
                        Text(model.batteryProtection.warning + "断开后自动恢复保护。")
                            .foregroundStyle(.orange)
                    }
                }

                #if THEME_STORE
                MarketCoverSettings()
                #endif

                UpSection {
                    NavigationLink {
                        UpPushedPage(title: "固件校验") { FirmwareHashView(model: model) }
                    } label: {
                        Label {
                            Text("固件哈希")
                        } icon: {
                            IconTile(symbol: "number", tint: .secondary)
                        }
                    }

                    NavigationLink {
                        UpPushedPage(title: "固件对比") { FirmwareDiffView(model: model) }
                    } label: {
                        Label {
                            Text("固件对比")
                        } icon: {
                            IconTile(symbol: "arrow.left.arrow.right", tint: .secondary)
                        }
                    }

                    Button {
                        model.runSelfTest(force: true)
                    } label: {
                        Label {
                            HStack {
                                Text("协议自检")
                                Spacer()
                                if let ok = model.selfTestOK {
                                    Text(ok ? "通过" : "失败")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(ok ? .green : .red)
                                }
                            }
                        } icon: {
                            IconTile(symbol: "checkmark.seal", tint: model.selfTestOK == false ? .red : .green)
                        }
                    }
                    .disabled(!model.isOperationIdle)

                    if !model.selfTestLines.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(model.selfTestLines.indices, id: \.self) { index in
                                Text(model.selfTestLines[index])
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("固件工具与校验")
                }

                UpSection {
                    LabeledRow("应用名称", value: RootView.appTitle)
                    LabeledRow("版本", value: installedVersion?.label ?? "未知")

                    NavigationLink {
                        UpPushedPage(title: "免责声明") { DisclaimerDocumentView(colorScheme: model.appearance.colorScheme) }
                    } label: {
                        Label {
                            Text("免责声明")
                        } icon: {
                            IconTile(symbol: "exclamationmark.shield.fill", tint: .gray)
                        }
                    }
                } header: {
                    Text("关于")
                } footer: {
                    Text("基于上游 Android 2.9.0 的 SwiftUI + CoreBluetooth 移植。固件写入有风险，请确认车型与固件包匹配。")
                }
            }
        }
    }
}

#if THEME_STORE
private struct MarketCoverSettings: View {
    @State private var size: Int64?
    @State private var clearing = false
    @State private var message = ""

    var body: some View {
        UpSection {
            HStack {
                Label {
                    Text("主题封面缓存")
                } icon: {
                    IconTile(symbol: "photo.on.rectangle", tint: .indigo)
                }
                Spacer()
                Text(size.map { $0 == 0 ? "0 字节" : ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
                    .foregroundStyle(.secondary)
            }
            Button("清理封面缓存") {
                clearing = true
                Task {
                    do {
                        try await MarketCoverCache.shared.clear()
                        size = 0
                        message = "封面缓存已清理。"
                    } catch {
                        size = try? await MarketCoverCache.shared.size()
                        message = "清理未完成，请稍后重试。"
                    }
                    clearing = false
                }
            }
            .disabled(clearing)
            .accessibilityIdentifier("clearMarketCoverCache")
        } header: {
            Text("主题市场")
        } footer: {
            Text(message + "已下载的主题和目录会保留。下次打开主题市场时将重新加载封面。")
        }
        .task {
            let current = try? await MarketCoverCache.shared.size()
            if !Task.isCancelled && !clearing { size = current }
        }
    }
}
#endif

struct ReleaseUpdateBanner: View {
    let version: AppVersion
    let installedVersion: AppVersion?
    let url: URL
    let onDismissUpdate: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("发现新版本 \(version.label)")
                    .font(.subheadline.weight(.semibold))
                if let installedVersion {
                    Text("当前 \(installedVersion.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Link("更新", destination: url)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityHint("打开 GitHub 发布页")
            Button {
                onDismissUpdate()
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("关闭此版本的更新提醒")
        }
    }
}

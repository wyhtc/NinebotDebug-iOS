import SwiftUI
import UIKit

extension RootView {
    // MARK: - ③ 写入

    var writeSection: some View {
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
                        writeLabel("写入 DIS 菜单配套固件 v14 TFT R4", lightingStatusText(model), symbol: "lightbulb.led")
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

                if model.profile.hasTFT {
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
                } else if model.profile == .f2z110max {
                    Text("F2z 110 Max 没有 TFT 资产，只提供 DIS 2401 原厂与显示解锁。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if model.profile == .mzmix2024 {
                    Button {
                        model.requestWrite(.lightingFirmwareMagic)
                    } label: {
                        writeLabel("写入魔改 R4（紫闪 · 解25 · 5700W · 90%）",
                                   "官方 R4 基底 + 自用参数",
                                   symbol: "wand.and.stars")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.lightingFirmwareMagicV5)
                    } label: {
                        writeLabel("写入魔改 v5（紫闪 · 解25 · 5700W · 90%）",
                                   "v14 Settings 基底 · 配套 TFT v17",
                                   symbol: "arrow.counterclockwise")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.tftPowerPanel)
                    } label: {
                        writeLabel("刷入 TFT 实用菜单 v19.4",
                                   FirmwareCatalog.mzMixMenuV194.fileName,
                                   symbol: "gauge.with.dots.needle.67percent")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.tftMenuV17Legacy)
                    } label: {
                        writeLabel("刷入 TFT 功率面板 v17",
                                   FirmwareCatalog.mzMixPowerPanelV17.fileName,
                                   symbol: "gauge.with.dots.needle.33percent")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.tftNosV55)
                    } label: {
                        writeLabel("刷入氮气动画 v55",
                                   "v17 基底 · 测试用 · 配 v14 Settings",
                                   symbol: "wind")
                    }
                    .disabled(!canWrite)

                    Button {
                        model.requestWrite(.tftNosV57)
                    } label: {
                        writeLabel("刷入氮气槽 v57",
                                   "status 恒 2 · percent 直通 · 配 v14 Settings",
                                   symbol: "aqi.medium")
                    }
                    .disabled(!canWrite)
                }

                // 灯条 / 油门爆闪 / 灯效与诊断：仅 MZMIX2024
                if model.profile == .mzmix2024 {
                    lightsRows
                    extraRows
                }
                // MZ3 30 的速度显示 0xFE
                if model.profile == .mz3_30 {
                    mz3Rows
                }
                // 电池容量：所有车型
                batteryRows
                // 调试台：所有车型
                debugRows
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
                if model.profile.isThirdPartySpeed {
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

    func writeLabel(_ title: String, _ subtitle: String?, symbol: String) -> some View {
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

    var canWrite: Bool {
        model.authenticated && !model.busy && model.selfTestOK == true
    }
}

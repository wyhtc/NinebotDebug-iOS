import SwiftUI
import UIKit

extension RootView {
    // MARK: - 关于

    var aboutSection: some View {
        Section {
            LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.9.0")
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
                model.runSelfTest(force: true)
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
}

import SwiftUI
import UIKit

extension RootView {
    // MARK: - 进度

    var progressSection: some View {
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

    var logSection: some View {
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
}

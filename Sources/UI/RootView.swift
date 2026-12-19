import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    /// 由 Replica 界面「完整功能」入口传入同一个 AppModel，保证切换界面时蓝牙不断；
    /// 独立打开（无参）时退回自建实例。
    @ObservedObject private var model: AppModel

    /// 从安卓界面「完整功能」进入时传入，返回即关闭整个设置层回到安卓界面。
    private let onClose: (() -> Void)?

    @MainActor
    init(model: AppModel? = nil, onClose: (() -> Void)? = nil) {
        _model = ObservedObject(wrappedValue: model ?? AppModel())
        self.onClose = onClose
    }

    @State var foldAdvanced = false
    @State var foldLightBar = false
    @State var foldThrottle = false
    @State var foldLighting = false
    @State var foldF7 = false
    @State var foldPowerDiag = false
    @State var foldPowerPeak = false
    @State var importingDIS = false
    @State var importingTFT = false

    /// 折叠组展开/收起带淡入淡出动画（与调试台默认 DisclosureGroup 一致）
    func animatedBinding(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                withAnimation(.easeInOut(duration: 0.25)) { binding.wrappedValue = newValue }
            }
        )
    }

    var body: some View {
        CompatNavigationStack {
            Form {
                connectionSection
                authSection
                writeSection
                if model.busy || !model.stage.isEmpty {
                    progressSection
                }
                logSection
                aboutSection
            }
            .disabled(model.busy)
            .overlay(alignment: .top) {
                if model.otaActive {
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("‹ 返回") { onClose() }
                    }
                }
            }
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

// MARK: - 文件导入

    func handleImport(_ result: Result<[URL], Error>, isTFT: Bool) {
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

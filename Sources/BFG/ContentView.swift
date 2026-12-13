import SwiftUI
import UIKit
import WebKit


struct BFGContentView: View {
    var onClose: (() -> Void)? = nil
    var bridge: VehicleBLEClient? = nil
    @StateObject private var model = BFGAppModel()

    var body: some View {
        CalibrationWebView(model: model)
            .ignoresSafeArea()
            .sheet(item: $model.riskPrompt) { prompt in
                RiskGateSheet(prompt: prompt, model: model)
                    .interactiveDismissDisabled(prompt.seconds > 0)
            }
            .sheet(isPresented: Binding(get: { !model.shareItems.isEmpty },
                                        set: { if !$0 { model.shareItems = [] } })) {
                ShareSheet(items: model.shareItems)
            }
            .sheet(isPresented: $model.showLicense) {
                LicenseSheet()
            }
            .onDisappear { model.cancelActiveWork() }
            .onAppear {
                model.onRequestClose = onClose
                model.bridge = bridge
            }
            .alert(item: $model.notice) { notice in
                Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("好")))
            }
    }
}

// MARK: - WebView

struct CalibrationWebView: UIViewRepresentable {
    let model: BFGAppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "BfgNative")
        controller.addUserScript(WKUserScript(
            source: """
            window.BfgNative = {
              action: function (action, value) {
                window.webkit.messageHandlers.BfgNative.postMessage({
                  action: String(action == null ? '' : action),
                  value: String(value == null ? '' : value)
                });
              }
            };
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        configuration.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.957, green: 0.969, blue: 0.984, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 15.0, *) {
            webView.underPageBackgroundColor = UIColor(red: 0.957, green: 0.969, blue: 0.984, alpha: 1)
        }
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.webView = webView
        model.webView = webView

        if let url = Bundle.main.url(forResource: "bfg-calibration-flow", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.loadHTMLString("<h1 style=\"font-family:-apple-system;padding:24px\">界面文件缺失</h1>",
                                   baseURL: nil)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let model: BFGAppModel
        weak var webView: WKWebView?

        init(model: BFGAppModel) {
            self.model = model
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "BfgNative",
                  let body = message.body as? [String: Any] else { return }
            let action = body["action"] as? String ?? ""
            let value = body["value"] as? String ?? ""
            Task { @MainActor in
                self.model.handle(action: action, value: value)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                self.model.webView = webView
                self.model.pushSnapshot()
            }
        }
    }
}

// MARK: - Risk gate

struct RiskGateSheet: View {
    let prompt: BFGAppModel.RiskPrompt
    @ObservedObject var model: BFGAppModel
    @State private var remaining: Int

    init(prompt: BFGAppModel.RiskPrompt, model: BFGAppModel) {
        self.prompt = prompt
        self.model = model
        _remaining = State(initialValue: prompt.seconds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: prompt.seconds >= 30 ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(prompt.seconds >= 30 ? Color.red : Color.orange)
                Text(prompt.title)
                    .font(.headline)
            }
            Text(prompt.message)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if remaining > 0 {
                Text("请仔细阅读，\(remaining) 秒后可确认")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.orange)
            }

            Spacer(minLength: 0)

            Button {
                model.riskPrompt = nil
            } label: {
                Text("取消")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)

            Button {
                let action = prompt.onConfirm
                model.riskPrompt = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { action() }
            } label: {
                Text(remaining > 0 ? "\(prompt.confirmTitle)（\(remaining)）" : prompt.confirmTitle)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(prompt.seconds >= 30 ? .red : .accentColor)
            .disabled(remaining > 0)
        }
        .padding(24)
        .presentationDetents([.height(prompt.seconds >= 30 ? 420 : 340)])
        .onAppear {
            guard prompt.seconds > 0 else { return }
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
                if remaining > 0 {
                    remaining -= 1
                } else {
                    timer.invalidate()
                }
            }
        }
    }
}

// MARK: - Share and license

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var licenseText: String {
        if let url = Bundle.main.url(forResource: "license", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return "BFG 电量校准\n\n本工具为第三方工具，与九号官方无关。请只在自己的车辆或获得授权的车辆上使用。"
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("BFG 电量校准")
                        .font(.title2.weight(.semibold))
                    Text("版本 " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(licenseText)
                        .font(.system(.footnote, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Text("iOS 版说明")
                        .font(.headline)
                    Text("""
                    • 安卓版的「导入九号出行 APK」「Root 读取本机」属于安卓虚拟机能力，iOS 无法实现；本版本改用蓝牙扫描车辆并临时密钥配对。
                    • 配对凭据只保存在内存中，彻底结束应用后需要重新配对。
                    • 参数备份保存在本机沙盒内，卸载应用会一并清除。
                    • 写入默认关闭，需在「设置 → 写入安全」开启；写入前会重新读取、备份并做实测电压交叉校验，写入后自动回读确认。
                    • 仪表盘写入需阅读 30 秒风险说明；每次写入后冷却 60 秒，单次运行最多 3 次。
                    """)
                    .font(.footnote)
                    Text("上游：github.com/sunce66666666/Ninebot-BFG-Calibration · 署名：极光枫叶good")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                .padding(20)
            }
            .navigationTitle("关于与使用声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
